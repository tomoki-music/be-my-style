// スレッドの画面下部に固定した入力欄(app/views/business/project_threads/show.html.haml の [data-thread-dock])。
// 見た目は business/atelier/thread_dock.scss。
// - 入力欄の実際の高さを --ba-thread-dock-height に入れ、ページ最後の余白(.ba-thread-dock-spacer)を合わせる。
//   ページの最後まで読んでいるときに入力欄が伸び縮みしても、最後の投稿が隠れないよう最後に合わせ直す(途中を読んでいるときは動かさない)。
// - 本文は入力に合わせて伸ばし、上限(CSS の max-height)を超えたら入力欄の中でスクロールする。
// - 「入力欄を隠す」/「メッセージを書く」で開閉する。フォームは消さずに隠すだけなので、本文・選んだファイルはそのまま残る。
// - ソフトウェアキーボードの高さ(visualViewport で分かる分)を --ba-keyboard-inset に入れ、入力欄をキーボードの上に出す。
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

    return function () {
      if (observer) observer.disconnect();
      listeners.forEach(function (remove) { remove(); });
      root.style.removeProperty('--ba-thread-dock-height');
      root.style.scrollPaddingBottom = '';
      root.style.removeProperty('--ba-keyboard-inset');
    };
  }
})();
