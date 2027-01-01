// Business のタイムライン / プロジェクトチャット入力欄(.business-composer)。
// マークアップは app/views/business/chat/_composer.html.haml。入力欄は書式なしの textarea。
// - 添付: 選んだファイルを一覧表示し、送信前に1件ずつ取り消せる。形式・容量・件数は
//   画面でも確認するが、最終的な判定はサーバー側(BusinessChatContent)で行う。
//   動画・音声は選んだ時点で保存先へ直接アップロードし(business/chat_media_upload.js)、進捗・再試行・取り消しを一覧に出す。
//   制限は常時は出さず、合わないファイルを選んだときだけ理由と制限を入力欄の下に出す。
// - 送信に失敗して戻ってきたとき(data-restore-draft="true")は、送信時に保存した本文を戻す。
// - 下書き(data-draft-key のある入力欄 = スレッド): 本文と返信先を端末(localStorage)に保存し、閉じた後・再読み込みの後も
//   続きを書けるようにする。この入力欄では上の「送信失敗時の復元」もこの下書きで行う(保存処理を二重にしない)。
//   会員・スレッドごとに分け、7日で消す。送信が成功したときだけ消す。ログアウト時と、別の会員の下書きは消す。
//   選んだファイルはブラウザの制約で保存できないため、本文・返信先だけを戻し、選び直しを案内する。
// - 動画の圧縮中だけの目印と、本文の保護(本文は下書きの無い入力欄 = お知らせ・個別メッセージだけ): 端末のメモリ不足などで画面が読み込み直されても
//   本文を戻せるよう、圧縮している間だけこのタブ(sessionStorage)に保存する。会員ごとに分け、圧縮が終わる・送信する・
//   ログアウトする・別の会員になると消す(送信済みの本文や、ほかの人の本文を戻さない)。
// - 添付画像の拡大表示([data-business-lightbox])。
(function () {
  'use strict';

  document.addEventListener('turbolinks:load', function () {
    document.querySelectorAll('[data-business-composer]').forEach(initComposer);
  });

  function initComposer(composer) {
    if (composer.dataset.composerInitialized === 'true') return;
    composer.dataset.composerInitialized = 'true';

    var textarea = composer.querySelector('.business-composer__textarea');
    var form = composer.closest('form');
    if (!textarea || !form) return;

    var files = initAttachments(composer, form);
    var draftKey = 'business-composer-draft:' + form.getAttribute('action');
    // 端末に保存できない(プライベートブラウズの制限など)ときは、送信失敗時の復元だけを従来どおり行う。
    var draft = composer.dataset.draftKey ? initPersistentDraft(composer, textarea, files) : null;
    if (!draft) restoreDraft(composer, textarea, draftKey);
    var guard = initCompressionGuard(composer, textarea, form, files, !draft);

    textarea.addEventListener('input', function () {
      if (composer.dataset.errorKind === 'empty' && textarea.value.trim() !== '') showError(composer, '');
    });

    form.addEventListener('submit', function (event) {
      var blocking = files.blockingMessage();
      if (blocking) {
        // rails-ujs(document で受ける)に届けず、送信ボタンを「送信中...」で止めない。
        event.preventDefault();
        event.stopPropagation();
        showError(composer, blocking, 'blocking');
        enableSubmit(form);
        return;
      }
      if (textarea.value.trim() !== '' || files.count() > 0) {
        if (guard) guard.clear();
        if (draft) {
          draft.saveNow();
        } else {
          saveDraft(draftKey, textarea.value);
        }
        return;
      }
      event.preventDefault();
      showError(composer, 'メッセージを入力するか、ファイルを選んでください。', 'empty');
      enableSubmit(form);
    });
  }

  // ---------- 本文の一時保存(サーバー側で送信できなかったときの復元用) ----------

  function saveDraft(key, value) {
    try { window.sessionStorage.setItem(key, value); } catch (e) { /* 保存できない環境では復元しない */ }
  }

  function restoreDraft(composer, textarea, key) {
    var draft = null;
    try {
      draft = window.sessionStorage.getItem(key);
      window.sessionStorage.removeItem(key);
    } catch (e) { return; }
    if (composer.dataset.restoreDraft === 'true' && draft && textarea.value === '') {
      textarea.value = draft;
      textarea.dispatchEvent(new CustomEvent('business-composer:filled'));
    }
  }

  // ---------- 動画の圧縮中だけの目印と本文の保護 ----------
  // 圧縮中に画面が読み込み直されたことを、戻ったときに伝える。本文は、下書きの無い入力欄(keepsBody)だけここに保存する。

  // 圧縮の残り時間の見込みがこれを超えたら、ほかの方法も案内する(秒)。
  var SLOW_COMPRESSION_SECONDS = 20 * 60;
  // 速い方法で圧縮できず、別の方法でやり直すときに伝える理由(business/video_compressor.js の onFallback)。
  var FALLBACK_REASONS = {
    unsupported: 'この端末・動画では速い方法を使えないため',
    mismatch: '速い方法では、向き・色・大きさが元の動画と合わなかったため',
    stalled: '速い方法が途中で進まなくなったため',
    memory: '速い方法では、端末のメモリが足りなかったため',
    failed: '速い方法が途中で失敗したため'
  };
  var GUARD_PREFIX = 'nakama-compress-body:v1:';
  var GUARD_TTL_MS = 60 * 60 * 1000;

  // owner 以外の会員の分を消す(owner が null なら全部)。
  function purgeGuards(owner) {
    try {
      Object.keys(window.sessionStorage).forEach(function (key) {
        if (key.indexOf(GUARD_PREFIX) === 0 && (owner === null || key.slice(GUARD_PREFIX.length).split(':')[0] !== owner)) {
          window.sessionStorage.removeItem(key);
        }
      });
    } catch (e) { /* 保存できない環境では何も残っていない */ }
  }

  function initCompressionGuard(composer, textarea, form, files, keepsBody) {
    var owner = String(composer.dataset.composerOwner || '');
    if (!owner) return null;
    var key = GUARD_PREFIX + owner + ':' + form.getAttribute('action');
    purgeGuards(owner);

    var data = null;
    try { data = parseDraft(window.sessionStorage.getItem(key)); } catch (e) { return null; }
    clear();
    if (data && data.expiresAt > Date.now()) {
      var restored = !!data.body && textarea.value === '';
      if (restored) {
        textarea.value = data.body;
        textarea.dispatchEvent(new CustomEvent('business-composer:filled'));
      }
      showError(composer, '動画の圧縮が中断されたため、' + (restored ? '本文を戻しました。' : '動画は添付されていません。') +
        '動画はもう一度選んでください。繰り返すときは端末のメモリ不足が考えられるため、ほかのアプリを閉じるか、短く切ってからお試しください。', 'attachment');
    }

    function clear() {
      try { window.sessionStorage.removeItem(key); } catch (e) { /* 保存できない環境 */ }
    }

    function sync() {
      if (draftsLocked) return;
      if (!files.compressing()) return clear();
      try {
        window.sessionStorage.setItem(key, JSON.stringify({ body: keepsBody ? textarea.value : '', expiresAt: Date.now() + GUARD_TTL_MS }));
      } catch (e) { /* 容量不足などは保存しない(投稿はできる) */ }
    }

    if (keepsBody) textarea.addEventListener('input', sync);
    composer.addEventListener('business-composer:media-changed', sync);
    return { clear: clear };
  }

  // ---------- 下書き(端末に保存。スレッドの入力欄) ----------

  var DRAFT_PREFIX = 'nakama-thread-draft:v1:';
  var DRAFT_TTL_MS = 7 * 24 * 60 * 60 * 1000;
  var DRAFT_SAVE_DELAY_MS = 500;
  // ログアウトを始めたら、この画面からは下書きを書かない(画面を離れるときの保存で書き戻さない)。
  var draftsLocked = false;

  function draftStorage() {
    try {
      var storage = window.localStorage;
      var probe = DRAFT_PREFIX + 'probe';
      storage.setItem(probe, '1');
      storage.removeItem(probe);
      return storage;
    } catch (e) {
      return null;
    }
  }

  function parseDraft(raw) {
    try {
      var data = JSON.parse(raw);
      return data && typeof data === 'object' ? data : null;
    } catch (e) {
      return null;
    }
  }

  // 期限切れ・壊れた下書きと、owner 以外の会員の下書きを消す(owner が null なら全部)。
  function purgeDrafts(storage, owner) {
    var now = Date.now();
    var keys = [];
    for (var i = 0; i < storage.length; i += 1) {
      var key = storage.key(i);
      if (key && key.indexOf(DRAFT_PREFIX) === 0) keys.push(key);
    }
    keys.forEach(function (key) {
      var keyOwner = key.slice(DRAFT_PREFIX.length).split(':')[0];
      var data = parseDraft(storage.getItem(key));
      if (owner === null || keyOwner !== owner || !data || !(data.expiresAt > now)) storage.removeItem(key);
    });
  }

  function initPersistentDraft(composer, textarea, files) {
    var storage = draftStorage();
    if (!storage) return null;

    var owner = String(composer.dataset.draftOwner || '');
    if (!owner) return null;
    var key = DRAFT_PREFIX + owner + ':' + composer.dataset.draftKey;
    var replyInput = composer.querySelector('[data-composer-reply-id]');
    var notice = composer.querySelector('[data-composer-draft-notice]');
    var replies = window.BusinessThreadReplies;
    var timer = null;

    try { purgeDrafts(storage, owner); } catch (e) { return null; }

    function read() {
      try { return parseDraft(storage.getItem(key)); } catch (e) { return null; }
    }

    function remove() {
      try { storage.removeItem(key); } catch (e) { /* 消せなくても期限で消える */ }
    }

    function write(data) {
      if (draftsLocked) return;
      if ((data.body || '').trim() === '' && !data.replyToId) return remove();
      var now = Date.now();
      data.savedAt = now;
      data.expiresAt = now + DRAFT_TTL_MS;
      try { storage.setItem(key, JSON.stringify(data)); } catch (e) { /* 容量不足などは保存しない(投稿はできる) */ }
    }

    function saveNow() {
      clearTimeout(timer);
      write({
        body: textarea.value,
        replyToId: replyInput && replyInput.value ? replyInput.value : null,
        hadAttachments: files.count() > 0
      });
    }

    function saveSoon() {
      clearTimeout(timer);
      timer = setTimeout(saveNow, DRAFT_SAVE_DELAY_MS);
    }

    function showNotice(message) {
      if (!notice) return;
      notice.querySelector('[data-composer-draft-text]').textContent = message;
      notice.hidden = false;
    }

    // 直前の送信が成功した: 本文の送信なら下書きを消す。スタンプの送信なら返信先だけ外す(本文は書きかけのまま)。
    var sent = composer.dataset.draftSent;
    var data = read();
    if (sent === 'message') {
      remove();
      data = null;
    } else if (sent === 'stamp' && data) {
      data.replyToId = null;
      write(data);
      data = read();
    }

    // 復元: 返信先が画面に無ければ(削除された・このスレッドの投稿ではない)外して、通常の投稿として戻す。
    if (data && textarea.value === '') {
      var restored = false;
      var messages = [];
      if (data.body) {
        textarea.value = data.body;
        textarea.dispatchEvent(new CustomEvent('business-composer:filled'));
        restored = true;
      }
      if (data.replyToId && replyInput && !replyInput.value) {
        if (replies && replies.setById(data.replyToId, { silent: true })) {
          restored = true;
        } else {
          messages.push('返信先のメッセージが見つからないため、通常の投稿として戻しました。');
        }
      }
      if (restored) {
        messages.unshift('下書きを復元しました。');
        if (data.hadAttachments) messages.push('添付ファイルは復元されません。必要ならもう一度選んでください。');
        showNotice(messages.join(' '));
      }
      saveNow();
    }

    textarea.addEventListener('input', saveSoon);
    composer.addEventListener('business-composer:reply-changed', saveNow);
    composer.addEventListener('change', function (event) {
      if (event.target.matches && event.target.matches('.business-composer__file-input')) saveSoon();
    });

    var discard = notice && notice.querySelector('[data-composer-draft-discard]');
    if (discard) {
      discard.addEventListener('click', function () {
        textarea.value = '';
        textarea.dispatchEvent(new CustomEvent('business-composer:filled'));
        if (replies) replies.setById(null, { silent: true });
        remove();
        notice.hidden = true;
        textarea.focus({ preventScroll: true });
      });
    }

    // 画面を閉じる・隠す・別の画面へ移る瞬間にも保存する(入力中の保存に加えて。こちらだけには頼らない)。
    function onHide() {
      if (document.visibilityState === 'hidden') saveNow();
    }
    document.addEventListener('visibilitychange', onHide);
    window.addEventListener('pagehide', saveNow);
    document.addEventListener('turbolinks:before-visit', saveNow);
    document.addEventListener('turbolinks:before-cache', function cleanup() {
      saveNow();
      document.removeEventListener('visibilitychange', onHide);
      window.removeEventListener('pagehide', saveNow);
      document.removeEventListener('turbolinks:before-visit', saveNow);
      document.removeEventListener('turbolinks:before-cache', cleanup);
    });

    return { saveNow: saveNow };
  }

  // ログアウトしたら、この端末に残っているスレッドの下書きと、圧縮中に保存した本文をすべて消す(次に使う人に見せない)。
  function isSignOut(url) {
    return /\/customers\/sign_out(?:$|[?#.])/.test(url || '');
  }

  function clearAllDrafts() {
    draftsLocked = true;
    purgeGuards(null);
    var storage = draftStorage();
    if (!storage) return;
    try { purgeDrafts(storage, null); } catch (e) { /* 消せない環境では何もしない */ }
  }

  document.addEventListener('submit', function (event) {
    var form = event.target;
    if (form && form.getAttribute && isSignOut(form.getAttribute('action'))) clearAllDrafts();
  }, true);

  document.addEventListener('click', function (event) {
    var link = event.target.closest && event.target.closest('a[data-method]');
    if (link && isSignOut(link.getAttribute('href'))) clearAllDrafts();
  }, true);

  // ---------- 添付 ----------

  function initAttachments(composer, form) {
    var input = composer.querySelector('.business-composer__file-input');
    var list = composer.querySelector('.business-composer__file-list');
    var maxFiles = parseInt(composer.dataset.maxFiles, 10);
    var maxSize = parseInt(composer.dataset.maxSize, 10);
    var totalMax = parseInt(composer.dataset.totalMaxSize, 10) || Infinity;
    var allowed = (composer.dataset.allowedExtensions || '').split(',');
    var allowedDescription = composer.dataset.allowedDescription || '';
    // DataTransfer を使えない古いブラウザでは、選び直しのみ(個別の取り消しは不可)。
    var canEdit = typeof DataTransfer === 'function';
    var selected = [];

    if (!input || !list) return { count: function () { return 0; }, blockingMessage: function () { return null; }, compressing: function () { return false; } };

    var media = window.BusinessChatMedia ? window.BusinessChatMedia.create(composer, form, {
      changed: function () {
        render();
        // 送信を止めた理由は、圧縮・アップロードの状態が変わったら消す(済んだ後まで残さない)。
        if (composer.dataset.errorKind === 'blocking') showError(composer, '');
        composer.dispatchEvent(new CustomEvent('business-composer:media-changed'));
      },
      progress: function (item) {
        if (item.progressEl) item.progressEl.value = item.progress;
        if (item.percentEl) item.percentEl.textContent = progressText(item);
        // 読み上げが続かないよう、案内の文は変わるときだけ書き換える。
        if (item.statusEl && item.statusEl.textContent !== workingText(item)) item.statusEl.textContent = workingText(item);
      },
      error: function (message) { showError(composer, message, 'attachment'); }
    }) : null;

    if (media) {
      // 圧縮中に別の画面へ移ったら止める(画面だけが切り替わり、変換が裏で動き続けるのを防ぐ)。
      var onPageShow = function (event) { if (event.persisted) render(); };
      document.addEventListener('turbolinks:before-render', function leave() {
        media.interrupt();
        document.removeEventListener('turbolinks:before-render', leave);
        window.removeEventListener('pagehide', media.interrupt);
        window.removeEventListener('pageshow', onPageShow);
      });
      window.addEventListener('pagehide', media.interrupt);
      window.addEventListener('pageshow', onPageShow);
    }

    function totalCount() { return selected.length + (media ? media.count() : 0); }
    function totalSize() {
      return selected.reduce(function (sum, file) { return sum + file.size; }, 0) + (media ? media.totalSize() : 0);
    }

    input.addEventListener('change', function () {
      var invalidType = [];
      var tooLarge = [];
      var overLimit = [];
      var overTotal = [];
      var mediaErrors = [];
      var incoming = Array.prototype.slice.call(input.files);
      var next = canEdit ? selected.slice() : [];
      var added = 0;
      var addedSize = 0;

      incoming.forEach(function (file) {
        var ext = (file.name.split('.').pop() || '').toLowerCase();
        var kind = media ? media.kindOf(file) : null;
        var count = next.length + (media ? media.count() : 0);
        var size = next.reduce(function (sum, f) { return sum + f.size; }, 0) + (media ? media.totalSize() : 0);
        if (kind) {
          // 動画・音声はフォームで送らず(EC2 を通さず)、保存先へ直接アップロードする。
          if (!media.available || !canEdit) {
            mediaErrors.push('この環境では動画・音声を添付できません（「' + file.name + '」）。');
          } else if (media.sizeError(file, kind)) {
            mediaErrors.push(media.sizeError(file, kind));
          } else if (count >= maxFiles) {
            overLimit.push(file.name);
          } else if (size + media.expectedSize(file, kind) > totalMax) {
            overTotal.push(file.name);
          } else {
            media.add(file, kind);
          }
          return;
        }
        if (file.name.indexOf('.') === -1 || allowed.indexOf(ext) === -1) {
          invalidType.push(file.name);
        } else if (file.size > maxSize) {
          tooLarge.push(file.name);
        } else if (count >= maxFiles) {
          overLimit.push(file.name);
        } else if (size + file.size > totalMax) {
          overTotal.push(file.name);
        } else {
          next.push(file);
        }
      });

      // 合わないファイルだけを外し、本文と有効なファイルの選択は残す。
      selected = next;
      syncInput();
      // DataTransfer が使えない環境で動画・音声が選ばれていたら、フォームで送らないよう選択ごと外す。
      if (!canEdit && mediaErrors.length) input.value = '';
      render();

      var messages = [];
      if (invalidType.length) {
        messages.push(quoted(invalidType) + 'は添付できない形式です。添付できるのは' + allowedDescription + 'です。');
      }
      if (tooLarge.length) {
        messages.push('1ファイル' + Math.round(maxSize / 1048576) + 'MB以内で選択してください（' + quoted(tooLarge) + 'は超えています）。');
      }
      if (overLimit.length) {
        messages.push('添付できるのは最大' + maxFiles + '件です（' + quoted(overLimit) + 'は追加していません）。');
      }
      if (overTotal.length) {
        messages.push('1回に添付できるファイルは合計' + Math.round(totalMax / 1048576) + 'MBまでです（' + quoted(overTotal) + 'は追加していません）。');
      }
      messages = messages.concat(mediaErrors);
      showError(composer, messages.join(' '), messages.length ? 'attachment' : '');
    });

    function syncInput() {
      if (!canEdit) return;
      var transfer = new DataTransfer();
      selected.forEach(function (file) { transfer.items.add(file); });
      input.files = transfer.files;
    }

    function render() {
      list.innerHTML = '';
      if (media) media.items().forEach(function (item) { list.appendChild(renderMedia(item)); });
      selected.forEach(function (file, index) {
        var item = document.createElement('li');
        item.className = 'business-composer__file';

        var name = document.createElement('span');
        name.className = 'business-composer__file-name';
        name.textContent = file.name + '（' + formatSize(file.size) + '）';
        item.appendChild(name);

        if (canEdit) {
          var remove = document.createElement('button');
          remove.type = 'button';
          remove.className = 'business-composer__file-remove';
          remove.setAttribute('aria-label', '「' + file.name + '」の添付を取り消す');
          remove.textContent = '×';
          remove.addEventListener('click', function () {
            selected.splice(index, 1);
            syncInput();
            render();
            if (composer.dataset.errorKind === 'attachment') showError(composer, '');
          });
          item.appendChild(remove);
        }
        list.appendChild(item);
      });
      list.hidden = totalCount() === 0;
    }

    // 残り時間は、圧縮を始めてからの実績で見積もる(business/video_compressor.js)。分からない間は出さない。
    function progressText(item) {
      if (item.state !== 'compressing' || typeof item.remaining !== 'number') return item.progress + '%';
      return item.progress + '%・残り' + (item.remaining < 60 ? '1分以内' : '約' + Math.ceil(item.remaining / 60) + '分');
    }

    function workingText(item) {
      if (item.state === 'compressing') return compressingText(item);
      return (item.originalSize ? '圧縮が終わりました。' : '') + (item.stage === 'send' ? 'アップロード中' : 'アップロードの準備中');
    }

    function compressingText(item) {
      var stage = { prepare: '圧縮の準備中', verify: '圧縮した動画を確認中' }[item.stage] ||
        (item.adjusting ? '容量に収まるように、画質をさらに下げて圧縮し直しています' : '圧縮中');
      return (item.fallback ? (FALLBACK_REASONS[item.fallback] || FALLBACK_REASONS.failed) + '、別の方法で初めからやり直しています。' : '') + stage +
        '（終わるとアップロードします。この画面を開いたままお待ちください）' +
        (item.remaining > SLOW_COMPRESSION_SECONDS ? '。この端末では時間がかかります。急ぐときは取り消して、動画を短く切るか、写真アプリなどで画質を下げて書き出してから選んでください。' : '');
    }

    // 圧縮した動画は、ボタンの「送信」で投稿まで済んだと思われやすいため、まだ投稿していないことと、段階ごとの時間を添える。
    function doneText(item) {
      if (!item.originalSize) return 'アップロード済み';
      return 'アップロード済み（圧縮 ' + formatSeconds(item.compressSeconds) + '・アップロード ' + formatSeconds(item.uploadSeconds) + '）。「送信」を押すと投稿されます。投稿の後、サーバーでの確認が終わると再生できます。';
    }

    function formatSeconds(seconds) {
      var total = Math.max(1, Math.round(seconds));
      return total < 60 ? total + '秒' : Math.floor(total / 60) + '分' + (total % 60) + '秒';
    }

    // 動画・音声の1件: 名前・状態(確認中/アップロード中の進捗/完了/失敗の理由)・再試行・取り消し。
    function renderMedia(item) {
      var row = document.createElement('li');
      row.className = 'business-composer__file business-composer__file--media is-' + item.state;

      var name = document.createElement('span');
      name.className = 'business-composer__file-name';
      name.textContent = (item.kind === 'video' ? '動画' : '音声') + '「' + item.file.name + '」（' +
        (item.originalSize ? formatSize(item.originalSize) + ' → ' : '') + formatSize(item.file.size) + '）';
      row.appendChild(name);

      var status = document.createElement('span');
      status.className = 'business-composer__file-status';
      status.setAttribute('role', item.state === 'failed' ? 'alert' : 'status');
      if (item.state === 'checking') status.textContent = '確認中…';
      if (item.state === 'offer') {
        status.textContent = Math.round(parseInt(composer.dataset.videoMaxSize, 10) / 1048576) +
          'MBを超えているため、このままでは添付できません。この端末で画質を下げれば添付できます（元の動画は送信しません）。';
      }
      item.statusEl = null;
      if (item.state === 'compressing' || item.state === 'uploading') {
        status.textContent = workingText(item);
        item.statusEl = status;
      }
      if (item.state === 'done') status.textContent = doneText(item);
      if (item.state === 'failed') status.textContent = item.message;
      row.appendChild(status);

      item.progressEl = null;
      item.percentEl = null;
      if (item.state === 'uploading' || item.state === 'compressing') {
        var progress = document.createElement('progress');
        progress.className = 'business-composer__file-progress';
        progress.max = 100;
        progress.value = item.progress;
        progress.setAttribute('aria-label', '「' + item.file.name + '」の' + (item.state === 'compressing' ? '圧縮' : 'アップロード') + 'の進み具合');
        item.progressEl = progress;
        row.appendChild(progress);
        var percent = document.createElement('span');
        percent.className = 'business-composer__file-percent';
        percent.setAttribute('aria-hidden', 'true');
        percent.textContent = progressText(item);
        item.percentEl = percent;
        row.appendChild(percent);
      }

      if (item.state === 'offer') {
        var compress = document.createElement('button');
        compress.type = 'button';
        compress.className = 'business-composer__file-compress';
        compress.textContent = '画質を下げて送信';
        compress.setAttribute('aria-label', '「' + item.file.name + '」の画質を下げて送信する');
        compress.addEventListener('click', function () { media.compress(item); });
        row.appendChild(compress);
      }

      if (item.state === 'failed' && item.retryable) {
        var retry = document.createElement('button');
        retry.type = 'button';
        retry.className = 'business-composer__file-retry';
        retry.textContent = '再試行';
        retry.setAttribute('aria-label', '「' + item.file.name + '」を再試行する');
        retry.addEventListener('click', function () { media.retry(item); });
        row.appendChild(retry);
      }

      var remove = document.createElement('button');
      remove.type = 'button';
      remove.className = 'business-composer__file-remove';
      remove.setAttribute('aria-label', '「' + item.file.name + '」の添付を取り消す');
      remove.textContent = '×';
      remove.addEventListener('click', function () {
        media.remove(item);
        if (composer.dataset.errorKind === 'attachment') showError(composer, '');
      });
      row.appendChild(remove);
      return row;
    }

    return {
      count: function () { return (canEdit ? selected.length : input.files.length) + (media ? media.count() : 0); },
      blockingMessage: function () { return media ? media.blockingMessage() : null; },
      compressing: function () { return media ? media.compressing() : false; }
    };
  }

  function formatSize(bytes) {
    if (bytes >= 1048576) return (bytes / 1048576).toFixed(1) + 'MB';
    return Math.max(1, Math.round(bytes / 1024)) + 'KB';
  }

  function quoted(names) {
    return names.map(function (name) { return '「' + name + '」'; }).join('');
  }

  // kind: 'empty'(本文もファイルも無い) / 'attachment'(添付の制限) / 'blocking'(圧縮・アップロードの途中) — 解消したときに消す対象を区別する。
  function showError(composer, message, kind) {
    var error = composer.querySelector('.business-composer__error');
    if (!error) return;
    error.textContent = message;
    error.hidden = message === '';
    composer.dataset.errorKind = message === '' ? '' : (kind || '');
  }

  // rails-ujs の disable-with で無効化された送信ボタンを戻す。
  function enableSubmit(form) {
    setTimeout(function () {
      form.querySelectorAll('[data-disable-with]').forEach(function (button) {
        if (window.Rails && window.Rails.enableElement) window.Rails.enableElement(button);
      });
    }, 0);
  }

  // ---------- 画像の拡大表示 ----------

  var lastTrigger = null;

  function dialog() {
    return document.querySelector('[data-business-lightbox-dialog]');
  }

  function closeLightbox() {
    var box = dialog();
    if (!box || box.hidden) return;
    box.hidden = true;
    box.querySelector('img').removeAttribute('src');
    if (lastTrigger) lastTrigger.focus();
  }

  document.addEventListener('click', function (event) {
    var trigger = event.target.closest('[data-business-lightbox]');
    var box = dialog();
    if (trigger && box) {
      event.preventDefault();
      lastTrigger = trigger;
      var image = box.querySelector('img');
      var thumb = trigger.querySelector('img');
      image.src = trigger.getAttribute('href');
      image.alt = thumb ? thumb.alt : '';
      box.hidden = false;
      box.querySelector('[data-business-lightbox-close]').focus();
      return;
    }
    if (box && !box.hidden && (event.target === box || event.target.closest('[data-business-lightbox-close]'))) {
      closeLightbox();
    }
  });

  document.addEventListener('keydown', function (event) {
    if (event.key === 'Escape') closeLightbox();
  });

  document.addEventListener('turbolinks:before-cache', closeLightbox);
})();
