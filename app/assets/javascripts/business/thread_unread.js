// スレッドの未読(app/views/business/project_threads/show.html.haml の [data-thread-unread])。
// - 開いたときの移動(1回だけ): URL で投稿を指定していれば(#post-project_chat-ID: 通知・返信の引用・送信後)その投稿、
//   未読があれば「ここから未読」の区切り、無ければ最新の投稿へ。画像の読み込みなどで位置がずれたら、
//   利用者が操作するまで(最長 ANCHOR_MS)合わせ直す。その後は新着・再描画で読んでいる位置を動かさない。
//   戻る/進む(Turbolinks の restore)では、ブラウザが覚えている位置のままにする。
// - 既読: 画面に表示された投稿に応じて、既読位置(ProjectThreadRead)を進めてサーバーへ送る。
//   既読位置より後の投稿を順に見て、表示済みか自分の投稿である間だけ進める(表示していない他人の投稿は飛ばさない。
//   自分の投稿へ移動しただけで、その上の未読を既読にしない)。タブが表示されていないときは進めない。
//   記録が無い人(初めて開く・この機能より前からの参加者)は、開いた時点の最新の投稿までを既読として始める(過去の投稿を未読にしない)。
(function () {
  'use strict';

  var ANCHOR_MS = 4000;
  var SEND_DELAY_MS = 800;
  var HASH_PATTERN = /^#post-project_chat-(\d+)$/;

  var cleanup = null;
  var restoring = false;

  document.addEventListener('turbolinks:visit', function (event) {
    restoring = !!(event.data && event.data.action === 'restore');
  });

  document.addEventListener('turbolinks:load', function () {
    if (cleanup) cleanup();
    cleanup = null;
    var restore = restoring;
    restoring = false;
    var list = document.querySelector('[data-thread-unread]');
    if (list) cleanup = init(list, restore);
  });

  document.addEventListener('turbolinks:before-cache', function () {
    if (cleanup) cleanup();
    cleanup = null;
  });

  function chatId(bubble) {
    return parseInt(bubble.id.replace('post-project_chat-', ''), 10);
  }

  // 投稿が見えている範囲(上部バー・下部の入力欄・下部ナビに隠れていない部分)。
  function visibleRange() {
    var top = 0;
    var bottom = window.innerHeight;
    var topbar = document.querySelector('.ba-topbar');
    if (topbar && topbar.getClientRects().length) top = Math.max(top, topbar.getBoundingClientRect().bottom);
    ['[data-thread-dock]', '.ba-bottomnav'].forEach(function (selector) {
      var el = document.querySelector(selector);
      if (!el || !el.getClientRects().length) return;
      var rect = el.getBoundingClientRect();
      if (rect.height > 0 && rect.top < bottom) bottom = Math.max(top, rect.top);
    });
    return { top: top, bottom: bottom };
  }

  function init(list, restore) {
    var bubbles = Array.prototype.slice.call(list.querySelectorAll('.ba-bubble[id^="post-project_chat-"]'));
    if (!bubbles.length) return null;

    var url = list.dataset.readUrl;
    var hasRecord = list.dataset.lastReadId !== undefined && list.dataset.lastReadId !== '';
    var latestId = chatId(bubbles[bubbles.length - 1]);
    var pointer = hasRecord ? parseInt(list.dataset.lastReadId, 10) : latestId;
    var sentPointer = hasRecord ? pointer : null; // 記録が無ければ、表示されたときに始点を保存する
    var seen = {};
    var sendTimer = null;
    var listeners = [];
    var stopAnchor = null;

    function listen(target, type, handler, options) {
      target.addEventListener(type, handler, options);
      listeners.push(function () { target.removeEventListener(type, handler, options); });
    }

    // ---------- 開いたときの移動 ----------
    function jumpTarget() {
      var match = window.location.hash.match(HASH_PATTERN);
      if (match) {
        var specified = document.getElementById('post-project_chat-' + match[1]);
        if (specified) return { el: specified, align: 'center' };
      }
      var divider = list.querySelector('[data-unread-divider]');
      if (divider) return { el: divider, align: 'start' };
      return { el: bubbles[bubbles.length - 1], align: 'end' };
    }

    function scrollToTarget(target) {
      var range = visibleRange();
      var rect = target.el.getBoundingClientRect();
      var height = range.bottom - range.top;
      var delta;
      if (target.align === 'start' || rect.height > height) {
        delta = rect.top - range.top - 8;
      } else if (target.align === 'end') {
        delta = rect.bottom - range.bottom + 8;
      } else {
        delta = rect.top - range.top - (height - rect.height) / 2;
      }
      if (Math.abs(delta) >= 2) window.scrollTo(0, window.scrollY + delta);
    }

    // 画像の読み込み・入力欄の高さの確定などで位置がずれたら、利用者が操作するまで合わせ直す。
    function anchorTo(target) {
      var done = false;
      var timer = null;
      var observer = null;
      var anchorListeners = [];

      function realign() {
        if (done) return;
        scrollToTarget(target);
        checkSeen();
      }
      function on(el, type, handler, options) {
        el.addEventListener(type, handler, options);
        anchorListeners.push(function () { el.removeEventListener(type, handler, options); });
      }
      function stop() {
        if (done) return;
        done = true;
        clearTimeout(timer);
        if (observer) observer.disconnect();
        anchorListeners.forEach(function (remove) { remove(); });
      }

      realign();
      ['wheel', 'touchstart', 'keydown', 'mousedown'].forEach(function (type) { on(window, type, stop, { passive: true }); });
      on(window, 'hashchange', stop);
      on(list, 'load', realign, true); // 画像の読み込み(load はバブリングしないので capture で受ける)
      if (typeof ResizeObserver === 'function') {
        observer = new ResizeObserver(realign);
        observer.observe(list);
        var dock = document.querySelector('[data-thread-dock]');
        if (dock) observer.observe(dock);
      }
      timer = setTimeout(stop, ANCHOR_MS);
      return stop;
    }

    // ---------- 既読 ----------
    function seenEnough(bubble, range) {
      var rect = bubble.getBoundingClientRect();
      if (rect.height === 0) return false;
      var shown = Math.min(rect.bottom, range.bottom) - Math.max(rect.top, range.top);
      return shown >= Math.min(rect.height, range.bottom - range.top) * 0.6;
    }

    function checkSeen() {
      if (document.visibilityState !== 'visible') return;
      var range = visibleRange();
      var next = pointer;
      for (var i = 0; i < bubbles.length; i += 1) {
        var bubble = bubbles[i];
        var id = chatId(bubble);
        if (id <= pointer) continue;
        if (!seen[id] && seenEnough(bubble, range)) seen[id] = true;
        if (seen[id] || bubble.classList.contains('ba-bubble--mine')) {
          next = Math.max(next, id);
        } else {
          break;
        }
      }
      // 後ろの投稿は、前の未読を表示し終えたあとで数える(先に見えた分は覚えておく)。
      for (var j = 0; j < bubbles.length; j += 1) {
        var later = chatId(bubbles[j]);
        if (later > next && !seen[later] && seenEnough(bubbles[j], range)) seen[later] = true;
      }
      pointer = next;
      if (sentPointer === null || pointer > sentPointer) scheduleSend();
    }

    function scheduleSend() {
      clearTimeout(sendTimer);
      sendTimer = setTimeout(send, SEND_DELAY_MS);
    }

    function send() {
      clearTimeout(sendTimer);
      sendTimer = null;
      if (!url || (sentPointer !== null && pointer <= sentPointer)) return;
      var value = pointer;
      var token = document.querySelector('meta[name="csrf-token"]');
      sentPointer = value;
      try {
        fetch(url, {
          method: 'PATCH',
          credentials: 'same-origin',
          keepalive: true,
          headers: {
            'Content-Type': 'application/json',
            Accept: 'application/json',
            'X-CSRF-Token': token ? token.content : '',
            'X-Requested-With': 'XMLHttpRequest'
          },
          body: JSON.stringify({ last_read_chat_id: value })
        }).catch(function () { if (sentPointer === value) sentPointer = null; });
      } catch (e) {
        sentPointer = null;
      }
    }

    function flush() {
      if (sendTimer) send();
    }

    var frame = null;
    function onScroll() {
      if (frame) return;
      frame = window.requestAnimationFrame(function () {
        frame = null;
        checkSeen();
      });
    }

    listen(window, 'scroll', onScroll, { passive: true });
    listen(window, 'resize', onScroll);
    listen(document, 'visibilitychange', function () {
      if (document.visibilityState === 'visible') {
        checkSeen();
      } else {
        flush();
      }
    });
    listen(window, 'pagehide', flush);

    // 入力欄の高さ(business/thread_dock.js)が決まってから動かす。
    window.requestAnimationFrame(function () {
      if (!restore) stopAnchor = anchorTo(jumpTarget());
      checkSeen();
    });

    return function () {
      if (stopAnchor) stopAnchor();
      if (frame) window.cancelAnimationFrame(frame);
      flush();
      listeners.forEach(function (remove) { remove(); });
    };
  }
})();
