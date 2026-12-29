// 個別メッセージの会話画面(app/views/business/direct_messages/show.html.haml の [data-dm-messages])。一覧画面では何もしない。
// - 開いたとき: URL でメッセージを指定していれば(#dm-message-ID)そのメッセージ、無ければ最新のメッセージへ移動する。
//   収まるなら入力欄も一緒に見せる。戻る/進む(Turbolinks の restore)では、ブラウザが覚えている位置のままにする。
// - 「一番上へ」: 先頭(最も古い)メッセージへ移動し、読み上げ・キーボード操作の位置もそこへ移す。会話は1画面に全件を出している。
// - 「一番下へ」: 開いたときと同じ見せ方で最新のメッセージへ移動する。その後に利用者が操作したら、合わせ直しはすぐやめる。
(function () {
  'use strict';

  // 画像の多い会話を遅い回線で開いても最新からずれないよう、長めに合わせ直す(利用者が操作したらすぐやめる)。
  var ANCHOR_MS = 15000;
  var HASH_PATTERN = /^#dm-message-\d+$/;

  var cleanup = null;
  var restoring = false;

  document.addEventListener('turbolinks:visit', function (event) {
    restoring = !!(event.data && event.data.action === 'restore');
  });

  function dispose() {
    if (cleanup) cleanup();
    cleanup = null;
  }

  document.addEventListener('turbolinks:load', function () {
    dispose();
    var restore = restoring;
    restoring = false;
    var list = document.querySelector('[data-dm-messages]');
    if (list) cleanup = init(list, restore);
  });

  document.addEventListener('turbolinks:before-cache', dispose);

  function init(list, restore) {
    var bubbles = list.querySelectorAll('.ba-bubble');
    if (!bubbles.length) return null;

    var topLink = document.querySelector('[data-dm-top]');
    var bottomLink = document.querySelector('[data-dm-bottom]');
    var stopAnchor = null;

    function latestTarget() {
      return { el: bubbles[bubbles.length - 1], align: 'end', tail: document.querySelector('[data-dm-compose]') };
    }

    function initialTarget() {
      var hash = window.location.hash;
      var specified = HASH_PATTERN.test(hash) ? document.getElementById(hash.slice(1)) : null;
      if (specified && specified !== bubbles[bubbles.length - 1]) return { el: specified, align: 'center' };
      return latestTarget();
    }

    function anchorTo(target) {
      if (stopAnchor) stopAnchor();
      stopAnchor = window.BusinessScrollAnchor.anchorTo(target, { list: list, maxMs: ANCHOR_MS, stopOnScroll: true });
    }

    function focusBubble(bubble) {
      bubble.setAttribute('tabindex', '-1');
      bubble.focus({ preventScroll: true });
    }

    function goToTop(event) {
      event.preventDefault();
      if (stopAnchor) stopAnchor();
      focusBubble(bubbles[0]);
      window.BusinessScrollAnchor.scrollToTarget({ el: bubbles[0], align: 'start' });
    }

    function goToBottom(event) {
      event.preventDefault();
      focusBubble(bubbles[bubbles.length - 1]);
      anchorTo(latestTarget());
    }

    if (topLink) topLink.addEventListener('click', goToTop);
    if (bottomLink) bottomLink.addEventListener('click', goToBottom);

    var frame = window.requestAnimationFrame(function () {
      if (!restore) anchorTo(initialTarget());
    });

    return function () {
      window.cancelAnimationFrame(frame);
      if (stopAnchor) stopAnchor();
      if (topLink) topLink.removeEventListener('click', goToTop);
      if (bottomLink) bottomLink.removeEventListener('click', goToBottom);
    };
  }
})();
