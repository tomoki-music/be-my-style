// スレッドの入力欄の @メンション。音楽側チャットの候補選択(public/chat_rooms/chat_mention_autocomplete.js の
// window.ChatMentions)を再利用する。入力欄には「@名前」を見せ、送信直前に `[@名前](customer:ID)` へ変換される。
//
// あちらはページ読み込みのたびに既存の入力欄の設定を片づけるため、ページ読み込み時ではなく、
// 入力欄に初めてフォーカスしたときに設定する(同じ入力欄に二重に設定しない)。
(function () {
  "use strict";

  var initialized = typeof WeakSet === "function" ? new WeakSet() : null;

  // ---------- 候補の位置 ----------
  // 入力欄(.business-composer)のすぐ上に、同じ左端でそろえて出す。上が狭く下の方が広いときだけ下に出す。
  // 見えている範囲(ソフトウェアキーボード・上部バーを除いた部分)に収まる高さにし、入りきらない分は候補欄の中でスクロールする。
  var GAP = 4;
  var MARGIN = 8;
  var MAX_HEIGHT = 264;
  var MIN_HEIGHT = 120;
  var MAX_WIDTH = 360;

  function anchorOf(textarea) {
    return textarea.closest(".business-composer") || textarea;
  }

  function visibleArea() {
    var viewport = window.visualViewport;
    var top = viewport ? viewport.offsetTop : 0;
    var bottom = top + (viewport ? viewport.height : window.innerHeight);
    var topbar = document.querySelector(".ba-topbar");
    if (topbar && topbar.getClientRects().length) top = Math.max(top, topbar.getBoundingClientRect().bottom);
    return { top: top, bottom: bottom };
  }

  function position(dropdown, textarea) {
    var rect = anchorOf(textarea).getBoundingClientRect();
    var area = visibleArea();
    var above = rect.top - GAP - area.top - MARGIN;
    var below = area.bottom - rect.bottom - GAP - MARGIN;
    var openBelow = above < MIN_HEIGHT && below > above;
    var width = Math.min(rect.width, MAX_WIDTH);
    var style = dropdown.style;

    // 位置を合わせ直しても、候補欄の中のスクロール位置は変えない(高さは上限だけを変える)。
    style.maxHeight = Math.max(0, Math.min(MAX_HEIGHT, openBelow ? below : above)) + "px";
    style.width = width + "px";
    style.left = rect.left + "px";
    style.top = (openBelow ? rect.bottom + GAP : rect.top - GAP - dropdown.offsetHeight) + "px";
  }

  // 入力欄の伸び縮み(返信先・添付の表示を含む)・キーボードの開閉・画面の回転に合わせて置き直す。
  function watch(textarea, reposition) {
    var frame = null;
    var viewport = window.visualViewport;
    // 入力欄の移動(business/thread_dock.js)が同じ出来事で行われるため、その反映後の位置で置く。
    function schedule() {
      if (frame) return;
      frame = window.requestAnimationFrame(function () {
        frame = null;
        reposition();
      });
    }

    var observer = typeof ResizeObserver === "function" ? new ResizeObserver(schedule) : null;
    if (observer) {
      observer.observe(anchorOf(textarea));
      var dock = textarea.closest("[data-thread-dock]");
      if (dock) observer.observe(dock);
    }
    if (viewport) {
      viewport.addEventListener("resize", schedule);
      viewport.addEventListener("scroll", schedule);
    }
    window.addEventListener("orientationchange", schedule);

    return function () {
      if (frame) window.cancelAnimationFrame(frame);
      if (observer) observer.disconnect();
      if (viewport) {
        viewport.removeEventListener("resize", schedule);
        viewport.removeEventListener("scroll", schedule);
      }
      window.removeEventListener("orientationchange", schedule);
    };
  }

  // 全角の「＠」でも候補を出す。選ぶと半角の「@名前」に置き換わる。
  var PLACEMENT = { className: "mention-autocomplete--composer", position: position, watch: watch, triggerChars: ["@", "＠"] };

  document.addEventListener("focusin", function (event) {
    var textarea = event.target;
    if (!textarea.matches || !textarea.matches("textarea[data-mention-candidates-url]")) return;
    if (!initialized || initialized.has(textarea)) return;
    if (!window.ChatMentions || typeof window.ChatMentions.initTextarea !== "function") return;

    initialized.add(textarea);
    window.ChatMentions.initTextarea(textarea, textarea.dataset.mentionCandidatesUrl, textarea.dataset.currentCustomerId, [], PLACEMENT);
  });
})();
