// NAKAMA の動画の圧縮(端末の中だけで行う)。100MB を超える動画を、アップロードの前に MP4(H.264 + AAC)へ作り直す。
// 元の動画はどこにも送らない。サーバー側での変換も行わない。できない端末・動画では、理由の code を付けて失敗させる。
// - 変換は Mediabunny(MPL-2.0。public/vendor/mediabunny)と、ブラウザの WebCodecs を使う。圧縮を選んだときだけ読み込む
// - 使えるかどうかは OS・ブラウザのバージョンでは決めず、実際に必要な機能(この動画の復号・H.264 の書き出し・音声)で確かめる
// - AAC の音声は作り直さずそのまま写す(音声の書き出しに対応していないブラウザでも音声が残り、音ズレも起きにくい)。
//   AAC 以外の音声は AAC に作り直す。作り直せないときは、音声を落とさずに失敗させる
// - 出力は小さく分けて書きためる。上限を超えた時点で止める。終わり・取り消し・失敗のどれでも、書きためた分を手放す
// 使い方: BusinessVideoCompressor.compress(file, options) → { promise, cancel }。呼び出し元は business/chat_media_upload.js。
(function () {
  'use strict';

  var MAX_LONG_EDGE = 1280;
  var MAX_FRAME_RATE = 30;
  // 30fps の撮影は端末の記録の丸めで 30.0x になる。それを超えるものだけ 30fps に落とす。
  var FRAME_RATE_TOLERANCE = 0.5;
  var MAX_VIDEO_BITRATE = 5000000;
  var AUDIO_BITRATE = 128000;
  // 目標の容量のうち、映像・音声に使う割合(残りは目次と、書き出しの揺れの分)。
  var PAYLOAD_RATIO = 0.95;
  var PAGE_SIZE = 4 * 1024 * 1024;
  // 画面を開いているのに、この時間まったく進まなければ止まったとみなす。
  var STALL_MS = 60000;
  // 変換後の長さ・音声の長さが、元とこれ以上違えば失敗とみなす(秒)。
  var DURATION_DRIFT = 1;

  var libraryPromise = null;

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
    return window.VideoEncoder.isConfigSupported({
      codec: 'avc1.64001f', width: 1280, height: 720, bitrate: 2500000, framerate: MAX_FRAME_RATE
    }).then(function (result) { return !!result.supported; }, function () { return false; });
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

  // 出力を PAGE_SIZE ごとに書きためる。最後に先頭付近を書き直すため、位置を指定して書けるようにする。
  function createSink(maxSize) {
    var pages = [];
    var size = 0;
    return {
      writable: new WritableStream({
        write: function (chunk) {
          var end = chunk.position + chunk.data.byteLength;
          if (end > maxSize) throw failure('too_large');
          var offset = 0;
          while (offset < chunk.data.byteLength) {
            var position = chunk.position + offset;
            var index = Math.floor(position / PAGE_SIZE);
            while (pages.length <= index) pages.push(new Uint8Array(PAGE_SIZE));
            var start = position % PAGE_SIZE;
            var length = Math.min(PAGE_SIZE - start, chunk.data.byteLength - offset);
            pages[index].set(chunk.data.subarray(offset, offset + length), start);
            offset += length;
          }
          size = Math.max(size, end);
        }
      }),
      size: function () { return size; },
      toFile: function (name) {
        var parts = pages.map(function (page, index) {
          return page.subarray(0, Math.min(PAGE_SIZE, size - index * PAGE_SIZE));
        });
        return new File(parts, name, { type: 'video/mp4' });
      },
      release: function () { pages = []; }
    };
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

  // options: libraryUrl / targetSize(目標) / maxSize(これを超えたら失敗) / maxDuration(秒) / onProgress(0〜100)
  function compress(file, options) {
    var stopped = null; // 止める理由(cancelled / stalled)
    var conversion = null;
    var input = null;
    var sink = createSink(options.maxSize);
    var lastActivity = Date.now();

    function check() { if (stopped) throw failure(stopped); }

    function stop(code) {
      if (stopped) return;
      stopped = code;
      if (conversion) conversion.cancel().catch(function () { /* 終わった変換 */ });
    }

    function touch() { lastActivity = Date.now(); }

    var watchdog = setInterval(function () {
      if (conversion && document.visibilityState === 'visible' && Date.now() - lastActivity > STALL_MS) stop('stalled');
    }, 5000);
    document.addEventListener('visibilitychange', touch);
    var releaseScreen = keepScreenOn();

    async function run() {
      var MB = await loadLibrary(options.libraryUrl);
      check();
      input = new MB.Input({ source: new MB.BlobSource(file), formats: MB.ALL_FORMATS });
      if (!(await input.canRead())) throw failure('unsupported');

      var video = await input.getPrimaryVideoTrack();
      if (!video || !(await video.canDecode())) throw failure('unsupported');
      var audio = await selectAudio(MB, input);
      var duration = await input.computeDuration(audio ? [video, audio.track] : [video]);
      if (!(duration > 0)) throw failure('unsupported');
      if (duration > options.maxDuration) throw failure('too_long');
      check();

      var videoOptions = await planVideo(MB, video, audio, duration, options.targetSize);
      var output = new MB.Output({
        format: new MB.Mp4OutputFormat({ fastStart: false }),
        target: new MB.StreamTarget(sink.writable)
      });
      conversion = await MB.Conversion.init({
        input: input,
        output: output,
        showWarnings: false,
        tags: {}, // 撮影場所などの付随情報は引き継がない
        video: function (track) { return track.id === video.id ? videoOptions : { discard: true }; },
        audio: function (track) {
          if (!audio || track.id !== audio.track.id) return { discard: true };
          return audio.copy ? { codec: 'aac' } : { codec: 'aac', quality: new MB.Quality({ bitrate: AUDIO_BITRATE }) };
        }
      });
      check();
      var lost = conversion.discardedTracks.filter(function (item) { return item.reason !== 'discarded_by_user'; });
      if (audio && lost.some(function (item) { return item.track.id === audio.track.id; })) throw failure('audio');
      if (!conversion.isValid || lost.length) throw failure('unsupported');

      conversion.onProgress = function (progress) {
        touch();
        if (options.onProgress) options.onProgress(Math.min(99, Math.floor(progress * 100)));
      };
      touch();
      await conversion.execute();
      check();

      var result = sink.toFile(outputName(file.name));
      if (result.size > options.maxSize) throw failure('too_large');
      await verify(MB, result, duration, audio);
      check();
      return result;
    }

    async function finish() {
      try {
        return await run();
      } catch (error) {
        if (stopped) throw failure(stopped, error);
        throw findFailure(error) || failure('failed', error);
      } finally {
        clearInterval(watchdog);
        document.removeEventListener('visibilitychange', touch);
        releaseScreen();
        if (input) input.dispose();
        sink.release();
        input = null;
        conversion = null;
      }
    }

    return { promise: finish(), cancel: function () { stop('cancelled'); } };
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
    return {
      track: chosen,
      copy: copy,
      bitrate: copy ? (await chosen.computePacketStats(500)).averageBitrate : AUDIO_BITRATE,
      duration: await chosen.computeDuration()
    };
  }

  // 縦横比を保って長辺 1280px 以内(拡大はしない)・最大 30fps。画質は、目標の容量に収まるビットレートにする。
  async function planVideo(MB, video, audio, duration, targetSize) {
    var width = await video.getDisplayWidth();
    var height = await video.getDisplayHeight();
    var scale = Math.min(1, MAX_LONG_EDGE / Math.max(width, height));
    // HDR は、縮小の処理(画面用の色への変換)を必ず通す。元が小さく縮小が要らない場合も、わずかに縮めて通す。
    if (scale === 1 && (await video.hasHighDynamicRange())) scale = 1 - 2 / Math.max(width, height);
    var budget = (targetSize * 8 * PAYLOAD_RATIO) / duration - (audio ? audio.bitrate : 0);
    if (!(budget > 0)) throw failure('too_large');
    var plan = {
      codec: 'avc',
      width: even(width * scale),
      height: even(height * scale),
      fit: 'fill',
      forceTranscode: true,
      quality: new MB.Quality({ bitrate: Math.round(Math.min(MAX_VIDEO_BITRATE, budget)), bitrateMode: 'variable' })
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
