// スレッドの画面下部に固定した入力欄(app/views/business/project_threads/show.html.haml の [data-thread-dock])。
// 見た目は business/atelier/thread_dock.scss。
// - 入力欄の実際の高さを --ba-thread-dock-height に入れ、ページ最後の余白(.ba-thread-dock-spacer)を合わせる。
//   ページの最後まで読んでいるときに入力欄が伸び縮みしても、最後の投稿が隠れないよう最後に合わせ直す(途中を読んでいるときは動かさない)。
// - 本文は入力に合わせて伸ばし、上限(CSS の max-height)を超えたら入力欄の中でスクロールする。
// - 「入力欄を隠す」/「メッセージを書く」で開閉する。フォームは消さずに隠すだけなので、本文・選んだファイルはそのまま残る。
// - ソフトウェアキーボードの高さ(visualViewport で分かる分)を --ba-keyboard-inset に入れ、入力欄をキーボードの上に出す。
// - 入力中に入力欄の外を指で縦にスクロールし始めたら、フォーカスを外してキーボードを閉じる(入力欄は表示したまま)。
//   タップ・自動スクロール・PC の操作・日本語の変換中では閉じない。閉じたときに読んでいる投稿の位置が大きく飛んだら戻す。
(function () {
  'use strict';

  var root = document.documentElement;
  var cleanup = null;

  document.addEventListener('turbolinks:load', function () {
    if (cleanup) cleanup();
    cleanup = null;
    var dock = document.querySelector('[data-thread-dock]');
    if (dock) cleanup = initDock(dock);
  });

  document.addEventListener('turbolinks:before-cache', function () {
    if (cleanup) cleanup();
    cleanup = null;
  });

  function initDock(dock) {
    var panel = dock.querySelector('[data-thread-dock-panel]');
    var hideButton = dock.querySelector('[data-thread-dock-hide]');
    var showButton = dock.querySelector('[data-thread-dock-show]');
    var textarea = dock.querySelector('.business-composer__textarea');
    var listeners = [];

    function listen(target, type, handler, options) {
      target.addEventListener(type, handler, options);
      listeners.push(function () { target.removeEventListener(type, handler, options); });
    }

    // ---------- 余白(入力欄の高さ) ----------
    var lastHeight = null;

    function atPageBottom() {
      return window.innerHeight + window.scrollY >= root.scrollHeight - 4;
    }

    function syncHeight() {
      var height = Math.ceil(dock.getBoundingClientRect().height);
      if (height === lastHeight) return;
      var stickToBottom = lastHeight !== null && height > lastHeight && atPageBottom();
      lastHeight = height;
      root.style.setProperty('--ba-thread-dock-height', height + 'px');
      // キーボード操作などで画面がスクロールしたとき、移った先が入力欄の裏に隠れないようにする。
      root.style.scrollPaddingBottom = height + 'px';
      if (stickToBottom) window.scrollTo(0, root.scrollHeight);
    }

    var observer = null;
    if (typeof ResizeObserver === 'function') {
      observer = new ResizeObserver(syncHeight);
      observer.observe(dock);
    } else {
      listen(window, 'resize', syncHeight);
      listen(dock, 'input', syncHeight);
      listen(dock, 'click', function () { setTimeout(syncHeight, 0); });
    }
    syncHeight();

    // ---------- 本文の自動の伸び縮み ----------
    function autosize() {
      if (!textarea) return;
      textarea.style.height = 'auto';
      textarea.style.height = textarea.scrollHeight + 2 + 'px';
    }
    if (textarea) {
      listen(textarea, 'input', autosize);
      // 下書きの復元・送信失敗後の本文の復元など、プログラムから本文を入れたとき。
      listen(textarea, 'business-composer:filled', autosize);
      autosize();
    }

    // ---------- 開閉 ----------
    function setOpen(open, moveFocus) {
      panel.hidden = !open;
      hideButton.hidden = !open;
      showButton.hidden = open;
      hideButton.setAttribute('aria-expanded', String(open));
      showButton.setAttribute('aria-expanded', String(open));
      dock.classList.toggle('is-collapsed', !open);
      if (!moveFocus) return;
      if (open && textarea) {
        textarea.focus({ preventScroll: true });
      } else if (!open) {
        showButton.focus({ preventScroll: true });
      }
    }

    if (panel && hideButton && showButton) {
      hideButton.hidden = false;
      listen(hideButton, 'click', function () { setOpen(false, true); });
      listen(showButton, 'click', function () { setOpen(true, true); });
      // 返信ボタンなどから「入力欄へ」と頼まれたら開く。
      listen(dock, 'thread-dock:open', function () { setOpen(true, false); });
    }

    // ---------- ソフトウェアキーボード ----------
    var viewport = window.visualViewport;
    function syncKeyboard() {
      var inset = Math.max(0, Math.round(window.innerHeight - viewport.height - viewport.offsetTop));
      // 拡大表示などの小さな差は無視する。
      root.style.setProperty('--ba-keyboard-inset', (inset > 80 ? inset : 0) + 'px');
    }
    if (viewport) {
      listen(viewport, 'resize', syncKeyboard);
      listen(viewport, 'scroll', syncKeyboard);
      syncKeyboard();
    }

    // ---------- 読むためのスクロールでキーボードを閉じる ----------
    var stopKeepPosition = textarea ? initDismissOnScroll() : null;

    function initDismissOnScroll() {
      var DISMISS_DISTANCE = 12; // これ未満の指の動きはタップとみなす
      var KEEP_MS = 1000;        // キーボードが閉じきるまで、読んでいる投稿の位置を見張る時間
      var JUMP_PX = 24;          // この差より大きい移動だけを「飛んだ」とみなして戻す
      var touch = null;
      var composing = false;
      var stopKeep = null;

      // 入力欄(長文のスクロール・ボタン・添付・スタンプ)、メンション候補(body 直下)、画像の拡大表示の上で始めた操作では閉じない。
      function keepsKeyboard(target) {
        if (!target || !target.closest) return true;
        return !!target.closest('[data-thread-dock], .mention-autocomplete, [data-business-lightbox-dialog]');
      }

      // 日本語の変換中に外すと、端末によっては変換中の文字が消えるため閉じない。
      listen(textarea, 'compositionstart', function () { composing = true; });
      listen(textarea, 'compositionend', function () { composing = false; });
      listen(textarea, 'blur', function () { composing = false; });

      // 指の操作(touch)だけを見る。プログラムからのスクロール(未読・返信元への移動、画像読み込みの位置合わせ)や
      // マウス・ホイール・キーボードの操作(PC)では touch が起きないので閉じない。
      listen(document, 'touchstart', function (event) {
        touch = null;
        if (event.touches.length !== 1 || document.activeElement !== textarea || keepsKeyboard(event.target)) return;
        touch = { x: event.touches[0].clientX, y: event.touches[0].clientY };
      }, { passive: true });

      listen(document, 'touchmove', function (event) {
        if (!touch) return;
        if (event.touches.length !== 1) { touch = null; return; }
        var dx = event.touches[0].clientX - touch.x;
        var dy = event.touches[0].clientY - touch.y;
        if (Math.max(Math.abs(dx), Math.abs(dy)) < DISMISS_DISTANCE) return;
        touch = null;
        if (Math.abs(dy) > Math.abs(dx)) dismiss();
      }, { passive: true });

      ['touchend', 'touchcancel'].forEach(function (type) {
        listen(document, type, function () { touch = null; }, { passive: true });
      });

      function dismiss() {
        if (composing || document.activeElement !== textarea) return;
        if (stopKeep) stopKeep();
        stopKeep = keepReadingPosition();
        // フォーカスを外すだけ。入力欄は表示したままで、本文・返信先・添付・下書きには触れない。
        textarea.blur();
      }

      return function () {
        if (stopKeep) stopKeep();
      };

      // 画面上での位置(キーボード表示中は visualViewport がずれていることがあるので、その分を引く)。
      function screenTop(el) {
        return el.getBoundingClientRect().top - (viewport ? viewport.offsetTop : 0);
      }

      // いま読んでいる投稿 = 上部バーより下に見えている最初の投稿。
      function readingAnchor() {
        var topbar = document.querySelector('.ba-topbar');
        var limit = topbar && topbar.getClientRects().length ? topbar.getBoundingClientRect().bottom : 0;
        var items = document.querySelectorAll('[data-thread-unread] > li');
        for (var i = 0; i < items.length; i += 1) {
          var rect = items[i].getBoundingClientRect();
          if (rect.height > 0 && rect.bottom - (viewport ? viewport.offsetTop : 0) > limit) return items[i];
        }
        return null;
      }

      // キーボードが閉じて表示領域が変わったときに投稿が大きく動いたら、その分だけ戻す。
      // 指によるスクロールの分(window の scroll)は基準を取り直すので、利用者の操作は打ち消さない。
      function keepReadingPosition() {
        var anchor = readingAnchor();
        if (!anchor || !viewport) return null;
        var last = screenTop(anchor);
        var stopped = false;
        var timer = setTimeout(stop, KEEP_MS);

        function onScroll() { last = screenTop(anchor); }
        function onViewportChange() {
          var now = screenTop(anchor);
          if (Math.abs(now - last) > JUMP_PX) window.scrollBy(0, now - last);
          last = screenTop(anchor);
        }
        function stop() {
          if (stopped) return;
          stopped = true;
          clearTimeout(timer);
          window.removeEventListener('scroll', onScroll);
          viewport.removeEventListener('resize', onViewportChange);
          viewport.removeEventListener('scroll', onViewportChange);
        }

        window.addEventListener('scroll', onScroll, { passive: true });
        viewport.addEventListener('resize', onViewportChange);
        viewport.addEventListener('scroll', onViewportChange);
        return stop;
      }
    }

    return function () {
      if (stopKeepPosition) stopKeepPosition();
      if (observer) observer.disconnect();
      listeners.forEach(function (remove) { remove(); });
      root.style.removeProperty('--ba-thread-dock-height');
      root.style.scrollPaddingBottom = '';
      root.style.removeProperty('--ba-keyboard-inset');
    };
  }
})();
