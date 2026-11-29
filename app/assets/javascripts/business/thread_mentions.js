// スレッドの入力欄の @メンション。音楽側チャットの候補選択(public/chat_rooms/chat_mention_autocomplete.js の
// window.ChatMentions)を再利用する。入力欄には「@名前」を見せ、送信直前に `[@名前](customer:ID)` へ変換される。
//
// あちらはページ読み込みのたびに既存の入力欄の設定を片づけるため、ページ読み込み時ではなく、
// 入力欄に初めてフォーカスしたときに設定する(同じ入力欄に二重に設定しない)。
(function () {
  "use strict";

  var initialized = typeof WeakSet === "function" ? new WeakSet() : null;

  document.addEventListener("focusin", function (event) {
    var textarea = event.target;
    if (!textarea.matches || !textarea.matches("textarea[data-mention-candidates-url]")) return;
    if (!initialized || initialized.has(textarea)) return;
    if (!window.ChatMentions || typeof window.ChatMentions.initTextarea !== "function") return;

    initialized.add(textarea);
    window.ChatMentions.initTextarea(textarea, textarea.dataset.mentionCandidatesUrl, textarea.dataset.currentCustomerId);
  });
})();
