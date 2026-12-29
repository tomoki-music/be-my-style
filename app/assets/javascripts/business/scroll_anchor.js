// 会話画面(スレッド: thread_unread.js / 個別メッセージ: direct_message_scroll.js)を開いたときの位置合わせ。
// 上部バー・会話の見出し・固定の入力欄・下部ナビに隠れていない範囲へ移動し、画像の読み込みなどで位置がずれたら、
// 利用者が操作するまで(最長 maxMs)合わせ直す。操作した後は動かさない。
(function () {
  'use strict';

  // 投稿が見えている範囲。
  function visibleRange() {
    var top = 0;
    var bottom = window.innerHeight;
    ['.ba-topbar', '[data-dm-header]'].forEach(function (selector) {
      var el = document.querySelector(selector);
      if (el && el.getClientRects().length) top = Math.max(top, el.getBoundingClientRect().bottom);
    });
    ['[data-thread-dock]', '.ba-bottomnav'].forEach(function (selector) {
      var el = document.querySelector(selector);
      if (!el || !el.getClientRects().length) return;
      var rect = el.getBoundingClientRect();
      if (rect.height > 0 && rect.top < bottom) bottom = Math.max(top, rect.top);
    });
    return { top: top, bottom: bottom };
  }

  // target: { el, align: 'start' | 'center' | 'end', tail }
  // tail: el の下にあり、el と一緒に収まるなら一緒に見せる要素(固定していない入力欄)。
  function scrollToTarget(target) {
    var range = visibleRange();
    var rect = target.el.getBoundingClientRect();
    var height = range.bottom - range.top;
    var bottom = rect.bottom;
    var delta;
    if (target.tail) {
      var tailBottom = target.tail.getBoundingClientRect().bottom;
      if (tailBottom - rect.top + 16 <= height) bottom = tailBottom;
    }
    if (target.align === 'start' || rect.height > height) {
      delta = rect.top - range.top - 8;
    } else if (target.align === 'end') {
      delta = bottom - range.bottom + 8;
    } else {
      delta = rect.top - range.top - (height - rect.height) / 2;
    }
    if (Math.abs(delta) >= 2) window.scrollTo(0, window.scrollY + delta);
  }

  // options: { list, maxMs, onAlign, stopOnScroll }。
  // stopOnScroll: 一覧の高さが変わっていないのに位置が動いたら、利用者のスクロール(スクロールバー・読み上げ操作など)とみなしてやめる。
  // 戻り値を呼ぶと合わせ直しをやめる。
  function anchorTo(target, options) {
    var done = false;
    var timer = null;
    var observer = null;
    var anchorListeners = [];
    var alignedY = 0;
    var alignedHeight = 0;

    function realign() {
      if (done) return;
      scrollToTarget(target);
      alignedY = window.scrollY;
      alignedHeight = options.list.offsetHeight;
      if (options.onAlign) options.onAlign();
    }
    function on(el, type, handler, listenerOptions) {
      el.addEventListener(type, handler, listenerOptions);
      anchorListeners.push(function () { el.removeEventListener(type, handler, listenerOptions); });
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
    if (options.stopOnScroll) {
      on(window, 'scroll', function () {
        if (options.list.offsetHeight === alignedHeight && Math.abs(window.scrollY - alignedY) > 24) stop();
      }, { passive: true });
    }
    on(options.list, 'load', realign, true); // 画像の読み込み(load はバブリングしないので capture で受ける)
    if (typeof ResizeObserver === 'function') {
      observer = new ResizeObserver(realign);
      observer.observe(options.list);
      var dock = document.querySelector('[data-thread-dock]');
      if (dock) observer.observe(dock);
    }
    timer = setTimeout(stop, options.maxMs);
    return stop;
  }

  window.BusinessScrollAnchor = { visibleRange: visibleRange, scrollToTarget: scrollToTarget, anchorTo: anchorTo };
})();
