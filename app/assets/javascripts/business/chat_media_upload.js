// NAKAMA の入力欄(.business-composer)で選んだ動画・音声を、ブラウザから保存先(S3)へ直接アップロードする。
// ファイル本体は EC2 を通らない。送信時はアップロード済みファイルの signed_id だけを hidden で送る。
// - アップロードの受付(形式・容量・件数の確認と署名付き URL の発行)は /business/media_uploads(Business::MediaUploadsController)
// - 進捗を出し、失敗したら理由と「再試行」、いつでも「取り消す」(取り消したファイルは保存先からも削除する)
// - 動画は選んだ時点で長さを確かめ(ブラウザが読めた場合だけ)、5分を超えるものはアップロードしない。最終判定はサーバー側
// - 本文はそのまま残す。アップロード中・失敗が残っている間は送信させない
// 使い方: business/chat_composer.js が BusinessChatMedia.create(composer, form, hooks) を呼ぶ。
(function () {
  'use strict';

  var DURATION_TOLERANCE = 0.5;
  var PROBE_TIMEOUT_MS = 8000;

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
        return videoLimitMessage + '。「' + file.name + '」は' + mb + 'MBを超えています。短く切るか、画質を下げて書き出してから選んでください。';
      }
      return '音声は1ファイル' + mb + 'MBまでです（「' + file.name + '」は超えています）。';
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
          start(item);
        });
      } else {
        start(item);
      }
      return item;
    }

    function start(item) {
      item.state = 'uploading';
      item.progress = 0;
      item.message = '';
      item.xhrs = [];
      item.signedId = null;
      hooks.changed();

      var createXhr = null;
      var upload = new window.ActiveStorage.DirectUpload(item.file, url, {
        directUploadWillCreateBlobWithXHR: function (xhr) {
          createXhr = xhr;
          item.xhrs.push(xhr);
        },
        directUploadWillStoreFileWithXHR: function (xhr) {
          item.xhrs.push(xhr);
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
      start(item);
    }

    // 取り消し: 送信中なら通信を止め、受付済み・アップロード済みなら保存先からも削除する。
    function remove(item) {
      item.xhrs.forEach(function (xhr) { try { xhr.abort(); } catch (e) { /* 終わった通信 */ } });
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

    // 送信をとめる理由(アップロード中・失敗が残っている)。送信してよければ null。
    function blockingMessage() {
      if (items.some(function (item) { return item.state === 'checking' || item.state === 'uploading'; })) {
        return '動画・音声のアップロードが終わるまでお待ちください。';
      }
      if (items.some(function (item) { return item.state === 'failed'; })) {
        return 'アップロードできなかったファイルがあります。再試行するか、取り消してから送信してください。';
      }
      return null;
    }

    function totalSize() {
      return items.reduce(function (sum, item) { return sum + item.file.size; }, 0);
    }

    // 送信後にページを離れても、送信済みのアップロードは削除しない(投稿に使われるため)。
    return {
      available: available,
      kindOf: kindOf,
      sizeError: sizeError,
      add: add,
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
      if (objectUrl) URL.revokeObjectURL(objectUrl);
      video.removeAttribute('src');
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
