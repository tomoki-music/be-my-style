// NAKAMA の動画の圧縮(端末の中だけで行う)。100MB を超える動画を、アップロードの前に MP4(H.264 + AAC)へ作り直す。
// 元の動画はどこにも送らない。サーバー側での変換も行わない。できない端末・動画では、理由の code を付けて失敗させる。
// - 変換は Mediabunny(MPL-2.0。public/vendor/mediabunny)と、ブラウザの WebCodecs を使う。圧縮を選んだときだけ読み込む
// - 使えるかどうかは OS・ブラウザのバージョンでは決めず、実際に必要な機能(この動画の復号・H.264 の書き出し・音声)で確かめる
// - AAC の音声は作り直さずそのまま写す(音声の書き出しに対応していないブラウザでも音声が残り、音ズレも起きにくい)。
//   AAC 以外の音声は AAC に作り直す。作り直せないときは、音声を落とさずに失敗させる
// - 出力は小さく分けて書きため、書き終えた分から Blob にして画面のメモリの外へ出す(全体をまとめて写さない)。
//   終わり・取り消し・失敗のどれでも、書きためた分を手放す
// - 書き出しが指定したビットレートを大きく超える場合に備え、途中の実績から仕上がりの容量を見積もる。
//   上限に収まらない見込みなら早めに止め、ビットレート・大きさを下げてやり直す
// - 元の動画は少しずつ読み、復号したフレームも数枚ずつしか持たない(使うメモリは、元の容量ではなく解像度で決まる)。
//   前の変換が端末の処理を手放してから次を始め、復号・書き出しを二重に動かさない
// - かかる時間は端末と動画の解像度で大きく変わるため、進み具合の実績から残り時間を見積もって伝える
// - 縮小の方法は2つ。速いほう(business/video_encoder_scaler.js。縮小を H.264 の書き出しに任せる)を先に使う。始めの1秒分と
//   できあがりを元の動画と見比べ、使えない・向きや色が合わない・途中で失敗した・進まないときは、1コマずつ縮小する方法
//   (business/video_frame_resizer.js)に1回だけ切り替えて、初めからやり直す。取り消したときは切り替えずに終わる
// - 端末の処理が返事をしなくなっても、呼び出し元には必ず結果を返す(取り消し・停止の検出は、変換の終わりを待たない)
// 使い方: BusinessVideoCompressor.compress(file, options) → { promise, cancel, stats }。呼び出し元は business/chat_media_upload.js。
(function () {
  'use strict';

  var MAX_LONG_EDGE = 1280;
  var MAX_FRAME_RATE = 30;
  // 30fps の撮影は端末の記録の丸めで 30.0x になる。それを超えるものだけ 30fps に落とす。
  var FRAME_RATE_TOLERANCE = 0.5;
  var MAX_VIDEO_BITRATE = 5000000;
  var AUDIO_BITRATE = 128000;
  // AAC の先頭にある、再生されない準備用の区間とみなす長さの上限(秒)。iPhone の録音では約 0.044 秒。
  var AUDIO_PRIMING_MAX = 0.15;
  // 目標の容量のうち、映像・音声に使う割合(残りは目次と、書き出しの揺れの分)。
  var PAYLOAD_RATIO = 0.95;
  var PAGE_SIZE = 4 * 1024 * 1024;
  // 画面を開いているのに、この時間まったく進まなければ止まったとみなす。
  var STALL_MS = 60000;
  // 縮小を書き出しに任せているときは、もう一方の方法に切り替えられるので、早めに見切る。
  var DIRECT_STALL_MS = 20000;
  // 縮小を書き出しに任せられるかを、始めに試す長さ(秒)と、見比べる時刻(秒)。できあがりでは全体に対する割合。
  var TRIAL_SECONDS = 1;
  var TRIAL_TIMES = [0.1, 0.6];
  var RESULT_TIMES = [0.2, 0.45, 0.7];
  // 縮小の方法を変えても結果が同じ理由。切り替えずに、そのまま失敗させる。
  var NO_FALLBACK = ['cancelled', 'load', 'too_large', 'too_long', 'audio', 'unreadable'];
  // 変換後の長さ・音声の長さが、元とこれ以上違えば失敗とみなす(秒)。
  var DURATION_DRIFT = 1;
  // 収まらないときのやり直しも含めた、変換の回数の上限(縮小の方法の切り替えの1回は別に数える)と、回ごとの長辺の上限。
  var LONG_EDGES = [MAX_LONG_EDGE, MAX_LONG_EDGE, 960, 640];
  // [進み具合(%), 見込みが上限の何倍を超えたらやり直すか]。始めのうちは見積もりが粗いので、大きく超えるときだけ止める。
  var OVERSHOOT_CHECKS = [[50, 1.02], [20, 1.1], [8, 1.3]];
  // 見積もりの起点にする進み具合。書き出しは進み具合より遅れて届くため、ここからの増え方で残りを見積もる。
  var ESTIMATE_FROM = 0.03;
  // やり直すときに、見積もりの誤差の分だけ余分に下げる割合。
  var RETRY_MARGIN = 0.9;
  var MIN_VIDEO_BITRATE = 150000;
  var SUPPORT_CHECK_TIMEOUT_MS = 10000;
  // 前の変換の後始末を待つ時間の上限(端末の処理が止まっていると終わらないことがある)。
  var RELEASE_TIMEOUT_MS = 5000;
  // 進み具合の割合が変わらない間も、残り時間を伝え直す間隔と、見積もりを始めるまでの時間。
  var REPORT_INTERVAL_MS = 5000;
  var ESTIMATE_AFTER_MS = 10000;

  var libraryPromise = null;
  var releasing = Promise.resolve(); // 前の変換の後始末

  function failure(code, cause) {
    var error = new Error('video compression: ' + code);
    error.code = code;
    error.cause = cause;
    return error;
  }

  function hasApis() {
    return !!(window.isSecureContext && window.VideoEncoder && window.VideoDecoder && window.VideoFrame &&
      window.WritableStream && window.Promise);
  }

  // 圧縮を勧める前の確認: H.264 の書き出しができるか(この動画を復号できるかは、始めるときに確かめる)。
  function canEncode() {
    if (!hasApis()) return Promise.resolve(false);
    var supported = window.VideoEncoder.isConfigSupported({
      codec: 'avc1.64001f', width: 1280, height: 720, bitrate: 2500000, framerate: MAX_FRAME_RATE
    }).then(function (result) { return !!result.supported; }, function () { return false; });
    // 返事がないままだと「確認中」で止まって見えるため、待つ時間を区切る。
    return Promise.race([supported, new Promise(function (resolve) {
      setTimeout(function () { resolve(false); }, SUPPORT_CHECK_TIMEOUT_MS);
    })]);
  }

  function loadLibrary(url) {
    if (window.Mediabunny) return Promise.resolve(window.Mediabunny);
    if (libraryPromise) return libraryPromise;
    libraryPromise = new Promise(function (resolve, reject) {
      var script = document.createElement('script');
      script.src = url;
      script.async = true;
      script.onload = function () {
        // 読み込めても、古いブラウザでは文法に対応しておらず使えないことがある。
        if (window.Mediabunny) resolve(window.Mediabunny); else reject(failure('unsupported'));
      };
      script.onerror = function () { script.remove(); reject(failure('load')); };
      document.head.appendChild(script);
    });
    libraryPromise.catch(function () { libraryPromise = null; });
    return libraryPromise;
  }

  // 出力を PAGE_SIZE ごとに書きためる。書き終えたページは Blob にする。最後に先頭付近を書き直すため、先頭のページは
  // そのまま残し、Blob にした後のページに書くときだけ読み戻す。
  function createSink(maxSize) {
    var pages = [];
    var size = 0;
    var released = false;

    async function write(chunk) {
      var end = chunk.position + chunk.data.byteLength;
      if (end > maxSize) throw failure('too_large');
      var offset = 0;
      while (offset < chunk.data.byteLength) {
        var position = chunk.position + offset;
        var index = Math.floor(position / PAGE_SIZE);
        while (pages.length <= index) pages.push(new Uint8Array(PAGE_SIZE));
        if (pages[index] instanceof Blob) {
          var restored = new Uint8Array(await pages[index].arrayBuffer());
          if (released) throw failure('cancelled');
          pages[index] = restored;
        }
        var start = position % PAGE_SIZE;
        var length = Math.min(PAGE_SIZE - start, chunk.data.byteLength - offset);
        pages[index].set(chunk.data.subarray(offset, offset + length), start);
        offset += length;
      }
      size = Math.max(size, end);
      for (var i = Math.floor(size / PAGE_SIZE) - 1; i > 0 && !(pages[i] instanceof Blob); i -= 1) pages[i] = new Blob([pages[i]]);
    }

    return {
      writable: new WritableStream({
        // 止めた後に届いた書き込みで、またメモリを使わない。
        write: function (chunk) { return released ? Promise.reject(failure('cancelled')) : write(chunk); }
      }),
      size: function () { return size; },
      toFile: function (name) {
        var parts = pages.map(function (page, index) {
          return page instanceof Blob ? page : page.subarray(0, Math.min(PAGE_SIZE, size - index * PAGE_SIZE));
        });
        return new File(parts, name, { type: 'video/mp4' });
      },
      release: function () { released = true; pages = []; }
    };
  }

  function remainingSeconds(progress, elapsed) {
    return progress > 0 && elapsed >= ESTIMATE_AFTER_MS ? (elapsed / 1000) * (1 - progress) / progress : null;
  }

  function even(value) { return Math.max(2, Math.round(value / 2) * 2); }

  // 圧縮中に画面が自動で消えると変換が止まるため、消えないようにする(対応していない・断られた場合は何もしない)。
  function keepScreenOn() {
    var lock = null;
    var ended = false;
    function request() {
      if (ended || !navigator.wakeLock || document.visibilityState !== 'visible') return;
      navigator.wakeLock.request('screen').then(function (value) {
        if (ended) value.release(); else lock = value;
      }).catch(function () { /* 省電力モードなど */ });
    }
    document.addEventListener('visibilitychange', request);
    request();
    return function () {
      ended = true;
      document.removeEventListener('visibilitychange', request);
      if (lock) lock.release().catch(function () { /* 解放済み */ });
    };
  }

  // options: libraryUrl / targetSize(目標) / maxSize(これを超えたら失敗) / maxDuration(秒) / onProgress(0〜100, 残りの秒数の見込み。分からない間は null) /
  // onAdjust(画質を下げてやり直すとき。進み具合は 0 に戻る) / onStage(段階が変わったとき: prepare / convert / verify) /
  // onFallback(縮小の方法を切り替えて初めからやり直すとき。理由: unsupported / mismatch / stalled / failed など)
  function compress(file, options) {
    var stopped = null; // 止める理由(cancelled / stalled / load)
    var conversion = null;
    var loading = true;
    var wasHidden = false; // 画面が隠れてから、まだ進んでいない
    var lastActivity = Date.now();
    var abandonDirect = null; // 縮小を書き出しに任せている間だけ: この回をあきらめて、もう一方の方法に移る
    // どの段階に時間がかかったかを伝えるための記録(ミリ秒)。attempts: 変換した回数 / resize: 最後の回の縮小の方法 /
    // directFailure: 縮小を書き出しに任せられなかった理由
    var stats = { attempts: 0, resize: null, directFailure: null, analyzeMs: 0, trialMs: 0, convertMs: 0, verifyMs: 0 };
    var rejectStopped;
    var stopSignal = new Promise(function (resolve, reject) { rejectStopped = reject; });
    stopSignal.catch(function () { /* 止めないまま終わった場合も含め、下の race で受け取る */ });

    function check() { if (stopped) throw failure(stopped); }

    function cancelConversion() {
      if (!conversion) return;
      var cancelled = conversion.cancel().catch(function () { /* 終わった変換 */ });
      conversion = null;
      releasing = Promise.race([cancelled, new Promise(function (resolve) { setTimeout(resolve, RELEASE_TIMEOUT_MS); })]);
    }

    // 変換の取り消しは、端末の処理が止まっていると終わらないことがある。待たずに結果を返す。
    function stop(code) {
      if (stopped) return;
      stopped = code;
      cancelConversion();
      rejectStopped(failure(code));
    }

    function touch() { lastActivity = Date.now(); }

    function progressed() {
      touch();
      if (document.visibilityState === 'visible') wasHidden = false;
    }

    function enterStage(stage) { if (!stopped && options.onStage) options.onStage(stage); }

    function onVisibilityChange() {
      if (document.visibilityState !== 'visible') wasHidden = true;
      touch();
    }

    var watchdog = setInterval(function () {
      if (document.visibilityState !== 'visible') return;
      var idle = Date.now() - lastActivity;
      if (abandonDirect && !wasHidden && idle > DIRECT_STALL_MS) abandonDirect(failure('stalled'));
      else if (idle > STALL_MS) stop(loading ? 'load' : 'stalled');
    }, 5000);
    document.addEventListener('visibilitychange', onVisibilityChange);
    var releaseScreen = keepScreenOn();

    async function run() {
      var MB = await loadLibrary(options.libraryUrl);
      loading = false;
      touch();
      var bitrateScale = 1;
      var attempt = 0;
      var allowDirect = true;
      for (;;) {
        await releasing;
        check();
        touch();
        var method = { allowDirect: allowDirect, direct: false };
        try {
          return await convert(MB, { longEdge: LONG_EDGES[attempt], bitrateScale: bitrateScale }, method);
        } catch (error) {
          if (stopped) throw error;
          var reason = describe(error);
          if (method.direct && canFallBack(reason.code)) {
            allowDirect = false;
            stats.directFailure = reason.code;
            touch();
            if (options.onFallback) options.onFallback(reason.code);
            continue;
          }
          if (!reason.projectedSize || attempt + 1 >= LONG_EDGES.length) throw error;
          bitrateScale *= Math.min(1, options.targetSize / reason.projectedSize) * RETRY_MARGIN;
          attempt += 1;
          touch();
          if (options.onAdjust) options.onAdjust();
        }
      }
    }

    // 画面が隠れて端末が処理を止めたときは、方法のせいではない。切り替えずに、画面を開いたままの再試行を案内する。
    function canFallBack(code) {
      return NO_FALLBACK.indexOf(code) === -1 && !(wasHidden && (code === 'failed' || code === 'stalled'));
    }

    // method.direct: 縮小を書き出しに任せたら true にして、呼び出し元に伝える。
    // 1回分の変換。上限に収まらない(見込みの)ときは、見込みの容量(projectedSize)を付けた too_large で失敗する。
    async function convert(MB, tuning, method) {
      var input = new MB.Input({ source: new MB.BlobSource(file), formats: MB.ALL_FORMATS });
      var sink = createSink(options.maxSize);
      var progressRatio = 0;
      var resizer = null;
      var scaler = null;
      var ended = false; // この回は終わった(裏に残った処理を、次の回に混ぜない)
      var rejectAttempt;
      var attemptSignal = new Promise(function (resolve, reject) { rejectAttempt = reject; });
      attemptSignal.catch(function () { /* 下の race で受け取る */ });
      stats.attempts += 1;
      enterStage('prepare');

      function checkAttempt() {
        check();
        if (ended) throw failure('cancelled');
      }

      async function begin(conversionOptions) {
        var created = await MB.Conversion.init(Object.assign({ input: input, showWarnings: false }, conversionOptions));
        checkAttempt();
        conversion = created;
        return created;
      }

      // 縮小を書き出しに任せた結果が、元の動画と同じ大きさの比・向き・色になっているかを確かめる。
      async function checkPicture(source, file, size, times, offset) {
        var made = new MB.Input({ source: new MB.BlobSource(file), formats: MB.ALL_FORMATS });
        try {
          var track = await made.getPrimaryVideoTrack();
          if (!track || Math.abs((await track.getDisplayWidth()) - size.width) > 2 || Math.abs((await track.getDisplayHeight()) - size.height) > 2 ||
            !(await window.BusinessVideoEncoderScaler.compare(MB, source, track, times, offset))) throw failure('mismatch');
        } finally {
          made.dispose();
        }
        checkAttempt();
      }

      // 始めの部分だけを変換して確かめる(最後まで変換してから使えないと分かる無駄を避ける)。
      async function tryDirect(video, videoOptions, size) {
        var start = Math.max(0, await video.getFirstTimestamp());
        var target = new MB.BufferTarget();
        var trial = await begin({
          output: new MB.Output({ format: new MB.Mp4OutputFormat({ fastStart: false }), target: target }),
          tags: {},
          trim: { start: start, end: start + TRIAL_SECONDS },
          video: function (track) { return track.id === video.id ? videoOptions : { discard: true }; },
          audio: function () { return { discard: true }; }
        });
        if (!trial.isValid) throw failure('unsupported');
        trial.onProgress = progressed;
        await trial.execute();
        checkAttempt();
        conversion = null;
        await checkPicture(video, new Blob([target.buffer]), size, TRIAL_TIMES, start);
        touch();
      }

      function tooLarge(projectedSize) {
        var error = failure('too_large');
        error.projectedSize = projectedSize;
        return error;
      }

      async function work() {
        var analyzeStartedAt = Date.now();
        if (!(await input.canRead())) throw failure('unsupported');

        var video = await input.getPrimaryVideoTrack();
        if (!video || !(await video.canDecode())) throw failure('unsupported');
        var audio = await selectAudio(MB, input);
        var duration = await input.computeDuration(audio ? [video, audio.track] : [video]);
        if (!(duration > 0)) throw failure('unsupported');
        if (duration > options.maxDuration) throw failure('too_long');
        checkAttempt();

        var videoOptions = await planVideo(MB, video, audio, duration, options.targetSize, tuning);
        var size = { width: videoOptions.width, height: videoOptions.height };
        var shrinks = size.width < (await video.getDisplayWidth()) || size.height < (await video.getDisplayHeight());
        var direct = method.allowDirect && shrinks && (await window.BusinessVideoEncoderScaler.canScale(video));
        checkAttempt();
        if (direct) {
          method.direct = true;
          abandonDirect = rejectAttempt;
          scaler = window.BusinessVideoEncoderScaler.start(MB, Math.max(size.width, size.height));
          ['width', 'height', 'fit'].forEach(function (key) { delete videoOptions[key]; });
          var trialStartedAt = Date.now();
          try {
            await tryDirect(video, videoOptions, size);
          } finally {
            stats.trialMs += Date.now() - trialStartedAt;
          }
        } else {
          resizer = window.BusinessVideoFrameResizer.start(MB, { frameRate: videoOptions.frameRate || null });
        }
        var output = new MB.Output({
          format: new MB.Mp4OutputFormat({ fastStart: false }),
          target: new MB.StreamTarget(sink.writable)
        });
        var main = await begin({
          output: output,
          tags: {}, // 撮影場所などの付随情報は引き継がない
          video: function (track) { return track.id === video.id ? videoOptions : { discard: true }; },
          audio: function (track) {
            if (!audio || track.id !== audio.track.id) return { discard: true };
            return audio.copy ? { codec: 'aac' } : { codec: 'aac', quality: new MB.Quality({ bitrate: AUDIO_BITRATE }) };
          }
        });
        var lost = main.discardedTracks.filter(function (item) { return item.reason !== 'discarded_by_user'; });
        if (audio && lost.some(function (item) { return item.track.id === audio.track.id; })) throw failure('audio');
        if (!main.isValid || lost.length) throw failure('unsupported');

        var last = -1;
        var lastReport = 0;
        var startedAt = Date.now();
        var origin = null; // 見積もりの起点
        main.onProgress = function (progress) {
          if (stopped || ended) return;
          progressed();
          progressRatio = progress;
          var percent = Math.min(99, Math.floor(progress * 100));
          var now = Date.now();
          if (percent === last && now - lastReport < REPORT_INTERVAL_MS) return;
          last = percent;
          lastReport = now;
          var size = sink.size();
          if (!origin && progress >= ESTIMATE_FROM) origin = { progress: progress, size: size };
          var projected = origin && progress > origin.progress ?
            size + (1 - progress) * (size - origin.size) / (progress - origin.progress) : 0;
          var limit = OVERSHOOT_CHECKS.find(function (item) { return percent >= item[0]; });
          if (limit && projected > options.maxSize * limit[1]) {
            cancelConversion();
            rejectAttempt(tooLarge(projected));
            return;
          }
          if (options.onProgress) options.onProgress(percent, remainingSeconds(progress, now - startedAt));
        };
        stats.analyzeMs += startedAt - analyzeStartedAt;
        touch();
        enterStage('convert');
        try {
          await Promise.race([main.execute(), attemptSignal]);
        } catch (error) {
          var reason = findFailure(error);
          if (reason && reason.code === 'too_large' && !reason.projectedSize) throw tooLarge(options.maxSize / Math.max(0.01, progressRatio));
          throw error;
        } finally {
          stats.convertMs += Date.now() - startedAt;
          stats.resize = direct ? 'encoder' : resizer.method();
        }
        checkAttempt();

        touch();
        enterStage('verify');
        var verifyStartedAt = Date.now();
        var result = sink.toFile(outputName(file.name));
        await verify(MB, result, duration, audio);
        if (direct) {
          var offset = Math.max(0, await input.getFirstTimestamp(audio ? [video, audio.track] : [video]));
          await checkPicture(video, result, size, RESULT_TIMES.map(function (ratio) { return ratio * duration; }), offset);
        }
        stats.verifyMs += Date.now() - verifyStartedAt;
        checkAttempt();
        return result;
      }

      try {
        return await Promise.race([work(), stopSignal, attemptSignal]);
      } finally {
        ended = true;
        abandonDirect = null;
        cancelConversion();
        if (scaler) scaler.release();
        if (resizer) resizer.release();
        input.dispose();
        sink.release();
      }
    }

    async function finish() {
      try {
        return await Promise.race([run(), stopSignal]);
      } catch (error) {
        if (stopped === 'cancelled') throw failure(stopped, error);
        var reason = stopped ? failure(stopped, error) : describe(error);
        // 画面が隠れている間に端末が処理を止めると、戻った後に失敗・停止として現れる。
        if (wasHidden && (reason.code === 'failed' || reason.code === 'stalled')) reason = failure('interrupted', error);
        throw reason;
      } finally {
        clearInterval(watchdog);
        document.removeEventListener('visibilitychange', onVisibilityChange);
        releaseScreen();
      }
    }

    return { promise: finish(), cancel: function () { stop('cancelled'); }, stats: stats };
  }

  // 例外から、利用者への案内を分けられる理由を決める。
  function describe(error) {
    var known = findFailure(error);
    if (known) return known;
    for (var current = error, depth = 0; current && depth < 5; current = current.cause, depth += 1) {
      if (current.name === 'NotReadableError' || current.name === 'NotFoundError') return failure('unreadable', error);
      if (current.name === 'QuotaExceededError' || current.name === 'RangeError') return failure('memory', error);
    }
    return failure('failed', error);
  }

  // 書き込み側で投げた理由(too_large)は、ライブラリの例外に包まれて届くことがある。
  function findFailure(error) {
    for (var current = error, depth = 0; current && depth < 5; current = current.cause, depth += 1) {
      if (typeof current.code === 'string' && /^video compression: /.test(current.message)) return current;
    }
    return null;
  }

  // 残す音声を1つ選ぶ。iPhone の動画には AAC のほかに空間オーディオなどの音声が入ることがあるため、AAC を優先する。
  async function selectAudio(MB, input) {
    var tracks = await input.getAudioTracks();
    if (!tracks.length) return null;
    var chosen = await input.getPrimaryAudioTrack();
    if ((await chosen.getCodec()) !== 'aac') {
      for (var i = 0; i < tracks.length; i += 1) {
        if ((await tracks[i].getCodec()) === 'aac') { chosen = tracks[i]; break; }
      }
    }
    var copy = (await chosen.getCodec()) === 'aac';
    if (!copy && !((await chosen.canDecode()) && (await MB.canEncodeAudio('aac', {
      numberOfChannels: await chosen.getNumberOfChannels(), sampleRate: await chosen.getSampleRate(),
      quality: new MB.Quality({ bitrate: AUDIO_BITRATE })
    })))) throw failure('audio');
    if (copy) await keepPriming(chosen);
    return {
      track: chosen,
      copy: copy,
      bitrate: copy ? (await chosen.computePacketStats(500)).averageBitrate : AUDIO_BITRATE,
      duration: await chosen.computeDuration()
    };
  }

  // ライブラリは音声を写すとき、再生されない準備用の区間(0秒より前)を、音の復元に要る分だけ残して切る。元の音声データと
  // 1つも変わらないように、その区間の始めから写させる。長い区間は、撮影後に切り取った部分の音声かもしれないため、残さない。
  async function keepPriming(track) {
    var hidden = -(await track.getFirstTimestamp());
    if (hidden > 0 && hidden <= AUDIO_PRIMING_MAX) track.getPreRollDuration = function () { return Promise.resolve(hidden); };
  }

  // 縦横比を保って長辺 1280px 以内(拡大はしない)・最大 30fps。画質は、目標の容量に収まるビットレートにする。
  // tuning: やり直しで下げる分(longEdge / bitrateScale)。
  async function planVideo(MB, video, audio, duration, targetSize, tuning) {
    var width = await video.getDisplayWidth();
    var height = await video.getDisplayHeight();
    var scale = Math.min(1, tuning.longEdge / Math.max(width, height));
    // HDR は、縮小の処理(画面用の色への変換)を必ず通す。元が小さく縮小が要らない場合も、わずかに縮めて通す。
    if (scale === 1 && (await video.hasHighDynamicRange())) scale = 1 - 2 / Math.max(width, height);
    var budget = (targetSize * 8 * PAYLOAD_RATIO) / duration - (audio ? audio.bitrate : 0);
    if (!(budget > 0)) throw failure('too_large');
    var bitrate = Math.max(MIN_VIDEO_BITRATE, Math.min(MAX_VIDEO_BITRATE, budget) * tuning.bitrateScale);
    var plan = {
      codec: 'avc',
      width: even(width * scale),
      height: even(height * scale),
      fit: 'fill',
      forceTranscode: true,
      quality: new MB.Quality({ bitrate: Math.round(bitrate), bitrateMode: 'variable' })
    };
    var stats = await video.computePacketStats();
    if (stats.averagePacketRate > MAX_FRAME_RATE + FRAME_RATE_TOLERANCE) plan.frameRate = MAX_FRAME_RATE;
    return plan;
  }

  // できあがった動画を読み直し、映像と(元にあれば)音声が最後まで入っていることを確かめる。
  async function verify(MB, file, duration, audio) {
    var input = new MB.Input({ source: new MB.BlobSource(file), formats: MB.ALL_FORMATS });
    try {
      var video = await input.getPrimaryVideoTrack();
      if (!video || (await video.getCodec()) !== 'avc') throw failure('failed');
      if (Math.abs((await input.computeDuration()) - duration) > DURATION_DRIFT) throw failure('failed');
      if (!audio) return;
      var track = await input.getPrimaryAudioTrack();
      if (!track || Math.abs((await track.computeDuration()) - audio.duration) > DURATION_DRIFT) throw failure('audio');
    } finally {
      input.dispose();
    }
  }

  function outputName(name) {
    return (name || 'video').replace(/\.[^.]*$/, '') + '.mp4';
  }

  window.BusinessVideoCompressor = { hasApis: hasApis, canEncode: canEncode, compress: compress };
})();
