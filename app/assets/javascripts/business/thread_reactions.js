// スレッド投稿のリアクション。押したら画面を読み込み直さずに件数と「付けている」状態を更新する。
// JavaScript が使えない場合はフォームの通常送信(投稿の位置へ戻る)で同じ操作ができる。
(function () {
  "use strict";

  function render(list, summary) {
    summary.reactions.forEach(function (reaction) {
      var button = list.querySelector('[data-reaction-type="' + reaction.type + '"]');
      if (!button) return;
      button.classList.toggle("is-mine", reaction.mine);
      button.setAttribute("aria-pressed", String(reaction.mine));
      button.setAttribute("aria-label", reaction.label + "（" + reaction.count + "件）" + (reaction.mine ? "・付けています" : ""));
      var count = button.querySelector(".ba-reaction__count");
      count.textContent = String(reaction.count);
      count.hidden = reaction.count === 0;
    });
  }

  document.addEventListener("submit", function (event) {
    var form = event.target;
    if (!form.matches || !form.matches("form[data-business-reaction]")) return;

    var list = form.closest("[data-reaction-summary]");
    if (!list || !window.fetch) return;

    event.preventDefault();
    var button = form.querySelector("button");
    if (button.disabled) return;
    button.disabled = true;

    var token = document.querySelector('meta[name="csrf-token"]');
    fetch(form.action, {
      method: "POST",
      body: new FormData(form),
      credentials: "same-origin",
      headers: { Accept: "application/json", "X-CSRF-Token": token ? token.content : "" }
    })
      .then(function (response) {
        if (!response.ok) throw new Error("reaction failed");
        return response.json();
      })
      .then(function (summary) {
        render(list, summary);
      })
      .catch(function () {
        window.alert("リアクションを保存できませんでした。時間をおいてもう一度お試しください。");
      })
      .then(function () {
        button.disabled = false;
      });
  });
})();
