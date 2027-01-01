// NAKAMA の入力欄(.business-composer)で選んだ動画・音声を、ブラウザから保存先(S3)へ直接アップロードする。
// ファイル本体は EC2 を通らない。送信時はアップロード済みファイルの signed_id だけを hidden で送る。
// - アップロードの受付(形式・容量・件数の確認と署名付き URL の発行)は /business/media_uploads(Business::MediaUploadsController)
// - 進捗を出し、失敗したら理由と「再試行」、いつでも「取り消す」(取り消したファイルは保存先からも削除する)
// - 動画は選んだ時点で長さを確かめ(ブラウザが読めた場合だけ)、5分を超えるものはアップロードしない。最終判定はサーバー側
// - 100MB を超える動画(1000MB まで)は、選んだ人が「画質を下げて送信」を選んだときだけ、端末の中で圧縮してからアップロードする
//   (business/video_compressor.js)。元の動画は送らない。圧縮できない・収まらないときは理由と、短く切るなどの方法を案内する
// - いまの段階(item.stage)を分けて伝える: 圧縮は prepare(準備) → convert(圧縮) → verify(できた動画の確認)、アップロードは prepare → send。
//   縮小の方法を切り替えてやり直したとき(item.fallback)は、その理由も伝える
// - 圧縮・アップロードにかかった時間を分けて覚え、終わったら一覧に出す(どちらに時間がかかったかを、利用者にも分かるようにする)
// - 本文はそのまま残す。アップロード中・失敗が残っている間は送信させない
// 使い方: business/chat_composer.js が BusinessChatMedia.create(composer, form, hooks) を呼ぶ。
(function () {
  'use strict';

  var DURATION_TOLERANCE = 0.5;
  var PROBE_TIMEOUT_MS = 8000;
  var MANUAL_GUIDE = '短く切るか、写真アプリなどで画質を下げて書き出してから選んでください。';
  // iPhone の写真の選択画面は、HEVC の動画を H.264 に変換してから渡すことがあり、撮影時より容量が増える。
  var CONVERTED_GUIDE = 'iPhone では、写真から選ぶと形式が変わって容量が増えることがあります。その場合は、動画を「ファイル」アプリに保存し、「ファイルを選択」から選ぶと、元の容量のまま選べます。';
  // 圧縮できなかった理由(BusinessVideoCompressor の code)ごとの案内。retry: やり直せば成功しうるもの。
  var COMPRESS_FAILURES = {
    unsupported: { message: 'この端末・ブラウザでは、この動画を圧縮できません。' + MANUAL_GUIDE },
    audio: { message: '音声を残したまま圧縮できない動画です。' + MANUAL_GUIDE },
    too_large: { message: '圧縮しても容量が収まりませんでした。' + MANUAL_GUIDE },
    too_long: { message: '動画が長すぎます。短く切ってから選んでください。' },
    load: { message: '圧縮の準備ができませんでした。通信状況を確かめて、再試行してください。', retry: true },
    stalled: { message: '圧縮が途中で止まりました。再試行するか、' + MANUAL_GUIDE, retry: true },
    interrupted: { message: '画面が消えたか、別のアプリに移ったため、圧縮が止まりました。この画面を開いたまま再試行してください。', retry: true },
    memory: { message: '端末のメモリが足りず、圧縮できませんでした。ほかのアプリやタブを閉じて再試行するか、' + MANUAL_GUIDE, retry: true },
    unreadable: { message: '動画を読み込めませんでした。取り消してから、もう一度選んでください。' },
    cancelled: { message: '圧縮を中断しました。再試行できます。', retry: true },
    failed: { message: '圧縮できませんでした。再試行するか、' + MANUAL_GUIDE, retry: true }
  };

  function create(composer, form, hooks) {
    var url = composer.dataset.mediaUploadUrl;
    var destroyUrl = composer.dataset.mediaDestroyUrl;
    var videoLimitMessage = composer.dataset.videoLimitMessage || '';
    var param = composer.dataset.mediaParam;
    var formats = {};
    try { formats = JSON.parse(composer.dataset.mediaFormats || '{}'); } catch (e) { formats = {}; }
    var limits = {
      video: parseInt(composer.dataset.videoMaxSize, 10),
      audio: parseInt(composer.dataset.audioMaxSize, 10)
    };
    var maxDuration = parseInt(composer.dataset.videoMaxDuration, 10);
    var compressor = window.BusinessVideoCompressor;
    var sourceMax = parseInt(composer.dataset.videoSourceMaxSize, 10) || 0;
    var items = [];
    var available = !!(url && destroyUrl && param && window.ActiveStorage && window.ActiveStorage.DirectUpload && window.XMLHttpRequest);

    function kindOf(file) {
      var name = file.name || '';
      if (name.indexOf('.') === -1) return null;
      return formats[name.split('.').pop().toLowerCase()] || null;
    }

    // 選んだ動画・音声を受け付けられない理由(容量)。受け付けられるなら null。
    // 動画は長さと容量の両方の条件を出す(サーバー側 Business::MediaUploads::Admission と同じ案内)。
    function sizeError(file, kind) {
      if (file.size <= limits[kind]) return null;
      var mb = Math.round(limits[kind] / 1048576);
      if (kind === 'video') {
        if (file.size > sourceMax) {
          // 切り上げて出す(わずかに超えた動画が「1000.0MB」と見えないように)。
          return videoLimitMessage + '。「' + file.name + '」は' + (Math.ceil(file.size / 1048576 * 10) / 10).toFixed(1) + 'MBで、' +
            Math.round(sourceMax / 1048576) + 'MBを超えているため、圧縮もできません。' + MANUAL_GUIDE + CONVERTED_GUIDE;
        }
        return compressor && compressor.hasApis() ? null : cannotCompress(file);
      }
      return '音声は1ファイル' + mb + 'MBまでです（「' + file.name + '」は超えています）。';
    }

    function cannotCompress(file) {
      return videoLimitMessage + '。「' + file.name + '」は' + Math.round(limits.video / 1048576) + 'MBを超えています。' + COMPRESS_FAILURES.unsupported.message;
    }

    // 添付したときの容量の見込み。圧縮する動画は、圧縮後の上限で数える。
    function expectedSize(file, kind) {
      return Math.min(file.size, limits[kind]);
    }

    function add(file, kind) {
      var item = { file: file, kind: kind, state: 'checking', progress: 0, signedId: null, xhrs: [], message: '' };
      items.push(item);
      hooks.changed();
      if (kind === 'video') {
        probeDuration(file, function (duration) {
          if (item.state === 'cancelled') return;
          if (duration && duration > maxDuration + DURATION_TOLERANCE) {
            remove(item);
            hooks.error(videoLimitMessage + '。「' + file.name + '」は' + formatDuration(duration) + 'です。短く切ってから選んでください。');
            return;
          }
          if (file.size > limits.video) offerCompression(item); else start(item);
        });
      } else {
        start(item);
      }
      return item;
    }

    // 圧縮するかどうかは本人に選んでもらう(state: offer)。書き出しに対応していない端末では、選ばせずに案内だけを出す。
    function offerCompression(item) {
      compressor.canEncode().then(function (supported) {
        if (item.state === 'cancelled') return;
        if (!supported) {
          remove(item);
          hooks.error(cannotCompress(item.file));
          return;
        }
        item.state = 'offer';
        hooks.changed();
      });
    }

    function compress(item) {
      if (item.state !== 'offer' && item.state !== 'failed') return;
      if (items.some(function (other) { return other.state === 'compressing'; })) {
        hooks.error('動画の圧縮は1本ずつ行います。先の圧縮が終わってからお試しください。');
        return;
      }
      item.state = 'compressing';
      item.progress = 0;
      item.message = '';
      item.adjusting = false;
      item.fallback = null;
      item.stage = 'prepare';
      item.remaining = null;
      var startedAt = Date.now();
      hooks.changed();

      var job = compressor.compress(item.file, {
        libraryUrl: composer.dataset.videoCompressorLibraryUrl,
        targetSize: parseInt(composer.dataset.videoCompressTargetSize, 10),
        maxSize: limits.video,
        maxDuration: maxDuration + DURATION_TOLERANCE,
        onProgress: function (percent, remaining) {
          if (item.state !== 'compressing') return;
          item.progress = percent;
          item.remaining = remaining;
          hooks.progress(item);
        },
        onAdjust: function () {
          if (item.state !== 'compressing') return;
          item.progress = 0;
          item.remaining = null;
          item.adjusting = true;
          hooks.changed();
        },
        onStage: function (stage) {
          if (item.state !== 'compressing') return;
          item.stage = stage;
          item.remaining = null;
          hooks.progress(item);
        },
        onFallback: function (reason) {
          if (item.state !== 'compressing') return;
          item.progress = 0;
          item.remaining = null;
          item.fallback = reason;
          hooks.changed();
        }
      });
      item.job = job;
      job.promise.then(function (file) {
        item.job = null;
        if (item.state !== 'compressing') return;
        // 元の動画への参照はここで手放す(以後のアップロードの再試行は、圧縮した動画で行う)。
        item.originalSize = item.file.size;
        item.compressSeconds = (Date.now() - startedAt) / 1000;
        item.file = file;
        start(item);
      }, function (error) {
        item.job = null;
        if (item.state !== 'compressing') return;
        var reason = COMPRESS_FAILURES[error.code] || COMPRESS_FAILURES.failed;
        item.state = 'failed';
        // 端末の中の失敗はサーバーに記録が残らないため、問い合わせで伝えてもらえる短い記号を添える。
        item.message = reason.message + '（記号: ' + (error.code || 'failed') + '-' + item.progress +
          (item.fallback ? '-' + item.fallback : '') + '）';
        item.retryable = !!reason.retry;
        hooks.changed();
      });
    }

    // 別の画面へ移るとき: 圧縮を止めて、端末の処理とメモリを手放す。戻る操作で同じ画面に戻った場合は再試行できる。
    // 画面を離れる途中なので hooks.changed は呼ばない(保護した本文を消さない。chat_composer.js の initCompressionGuard)。
    function interrupt() {
      items.forEach(function (item) {
        if (!item.job) return;
        item.job.cancel();
        item.state = 'failed';
        item.message = COMPRESS_FAILURES.cancelled.message;
        item.retryable = true;
      });
    }

    function start(item) {
      item.state = 'uploading';
      item.stage = 'prepare';
      item.progress = 0;
      item.message = '';
      item.xhrs = [];
      item.signedId = null;
      var startedAt = Date.now();
      hooks.changed();

      var createXhr = null;
      var upload = new window.ActiveStorage.DirectUpload(item.file, url, {
        directUploadWillCreateBlobWithXHR: function (xhr) {
          createXhr = xhr;
          item.xhrs.push(xhr);
        },
        directUploadWillStoreFileWithXHR: function (xhr) {
          item.xhrs.push(xhr);
          item.stage = 'send';
          hooks.progress(item);
          // 署名付き URL の発行が済んだ(保存先にファイルの記録ができた)。取り消すときに削除できるよう覚えておく。
          if (createXhr && createXhr.response && createXhr.response.signed_id) item.signedId = createXhr.response.signed_id;
          xhr.upload.addEventListener('progress', function (event) {
            if (!event.lengthComputable) return;
            item.progress = Math.round((event.loaded / event.total) * 100);
            hooks.progress(item);
          });
        }
      });

      upload.create(function (error, blob) {
        if (item.state === 'cancelled') {
          if (blob && blob.signed_id) destroy(blob.signed_id);
          return;
        }
        if (error) {
          item.state = 'failed';
          item.message = serverMessage(createXhr) || 'アップロードできませんでした。通信状況を確かめて、再試行してください。';
          // 受付の時点で断られたもの(形式・容量・件数)は、再試行しても同じなので再試行を出さない。
          item.retryable = !(createXhr && createXhr.status >= 400 && createXhr.status < 500);
          // 保存先への送信の途中で失敗したものは、受付済みの記録を削除してからやり直す。
          if (item.signedId) { destroy(item.signedId); item.signedId = null; }
          hooks.changed();
          return;
        }
        item.signedId = blob.signed_id;
        item.uploadSeconds = (Date.now() - startedAt) / 1000;
        item.state = 'done';
        item.progress = 100;
        syncHiddenInputs();
        hooks.changed();
      });
    }

    function serverMessage(xhr) {
      if (!xhr || !xhr.response) return null;
      var body = xhr.response;
      if (typeof body === 'string') {
        try { body = JSON.parse(body); } catch (e) { return null; }
      }
      return body && body.error ? body.error : null;
    }

    function retry(item) {
      if (item.state !== 'failed') return;
      if (item.file.size > limits[item.kind]) compress(item); else start(item);
    }

    // 取り消し: 圧縮中なら止め、送信中なら通信を止め、受付済み・アップロード済みなら保存先からも削除する。
    function remove(item) {
      item.xhrs.forEach(function (xhr) { try { xhr.abort(); } catch (e) { /* 終わった通信 */ } });
      if (item.job) item.job.cancel();
      if (item.signedId) destroy(item.signedId);
      item.state = 'cancelled';
      items = items.filter(function (other) { return other !== item; });
      syncHiddenInputs();
      hooks.changed();
    }

    function destroy(signedId) {
      var token = document.querySelector('meta[name="csrf-token"]');
      if (!window.fetch) return;
      window.fetch(destroyUrl + '/' + encodeURIComponent(signedId), {
        method: 'DELETE',
        credentials: 'same-origin',
        headers: { 'X-CSRF-Token': token ? token.content : '', Accept: 'application/json' }
      }).catch(function () { /* 残ったものはサーバー側の片づけで消える */ });
    }

    function syncHiddenInputs() {
      form.querySelectorAll('input[data-business-media-signed-id]').forEach(function (input) { input.remove(); });
      items.forEach(function (item) {
        if (item.state !== 'done' || !item.signedId) return;
        var input = document.createElement('input');
        input.type = 'hidden';
        input.name = param;
        input.value = item.signedId;
        input.setAttribute('data-business-media-signed-id', 'true');
        form.appendChild(input);
      });
    }

    // 送信をとめる理由(圧縮の選択待ち・圧縮中・アップロード中・失敗が残っている)。送信してよければ null。
    function blockingMessage() {
      if (items.some(function (item) { return item.state === 'offer'; })) {
        return '容量の大きい動画があります。「画質を下げて送信」を選ぶか、取り消してから送信してください。';
      }
      if (items.some(function (item) { return item.state === 'compressing'; })) {
        return '動画の圧縮とアップロードが終わるまでお待ちください。';
      }
      if (items.some(function (item) { return item.state === 'checking' || item.state === 'uploading'; })) {
        return '動画・音声のアップロードが終わるまでお待ちください。';
      }
      if (items.some(function (item) { return item.state === 'failed'; })) {
        return 'アップロードできなかったファイルがあります。再試行するか、取り消してから送信してください。';
      }
      return null;
    }

    function totalSize() {
      return items.reduce(function (sum, item) { return sum + expectedSize(item.file, item.kind); }, 0);
    }

    // 送信後にページを離れても、送信済みのアップロードは削除しない(投稿に使われるため)。
    return {
      available: available,
      kindOf: kindOf,
      sizeError: sizeError,
      expectedSize: expectedSize,
      add: add,
      compress: compress,
      interrupt: interrupt,
      // 圧縮中、または圧縮した動画のアップロード中(端末の負荷が高く、画面が読み込み直されることがある間)。
      compressing: function () {
        return items.some(function (item) { return item.state === 'compressing' || (item.state === 'uploading' && item.originalSize); });
      },
      retry: retry,
      remove: remove,
      items: function () { return items.slice(); },
      count: function () { return items.length; },
      totalSize: totalSize,
      blockingMessage: blockingMessage
    };
  }

  // 動画の長さ(秒)をブラウザで読む。読めない形式(端末が対応していないコーデックなど)・時間切れは null(サーバー側で確かめる)。
  function probeDuration(file, callback) {
    var done = false;
    var video = document.createElement('video');
    var objectUrl = null;
    function finish(value) {
      if (done) return;
      done = true;
      video.removeAttribute('src');
      video.load(); // src を外すだけでは、読み込んだ動画を手放さないブラウザがある
      if (objectUrl) URL.revokeObjectURL(objectUrl);
      callback(value);
    }
    try {
      objectUrl = URL.createObjectURL(file);
    } catch (e) {
      finish(null);
      return;
    }
    video.preload = 'metadata';
    video.muted = true;
    video.addEventListener('loadedmetadata', function () {
      finish(isFinite(video.duration) ? video.duration : null);
    });
    video.addEventListener('error', function () { finish(null); });
    setTimeout(function () { finish(null); }, PROBE_TIMEOUT_MS);
    video.src = objectUrl;
  }

  function formatDuration(seconds) {
    var total = Math.ceil(seconds);
    var minutes = Math.floor(total / 60);
    var rest = total % 60;
    return minutes + '分' + (rest < 10 ? '0' : '') + rest + '秒';
  }

  window.BusinessChatMedia = { create: create };
})();
