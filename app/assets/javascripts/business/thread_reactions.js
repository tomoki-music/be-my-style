// スレッド投稿のリアクション。押したら画面を読み込み直さずに件数と「付けている」状態を更新する。
// JavaScript が使えない場合はフォームの通常送信(投稿の位置へ戻る)で同じ操作ができる。
(function () {
  "use strict";

  function render(list, summary) {
    var total = 0;
    summary.reactions.forEach(function (reaction) {
      total += reaction.count;
      var button = list.querySelector('[data-reaction-type="' + reaction.type + '"]');
      if (!button) return;
      button.classList.toggle("is-mine", reaction.mine);
      button.setAttribute("aria-pressed", String(reaction.mine));
      button.setAttribute("aria-label", reaction.label + "（" + reaction.count + "件）" + (reaction.mine ? "・付けています" : ""));
      var count = button.querySelector(".ba-reaction__count");
      count.textContent = String(reaction.count);
      count.hidden = reaction.count === 0;
    });
    var who = list.querySelector(".ba-reactions__who-item");
    if (who) who.hidden = total === 0;
  }

  // 「リアクションした人」。付け外しのボタンとは別のボタンで、一覧をダイアログで開くだけ(リアクションは変えない)。
  // 一覧はサーバーで閲覧権限を確かめてから返す。dialog が使えない・取得に失敗したときは一覧の画面へ移る。
  var dialog = null;

  function ensureDialog() {
    if (dialog) return dialog;
    dialog = document.createElement("dialog");
    dialog.className = "ba-reactors-dialog";
    dialog.setAttribute("aria-labelledby", "ba-reactors-dialog-title");
    dialog.innerHTML =
      '<div class="ba-reactors-dialog__header">' +
      '<h2 class="ba-reactors-dialog__title" id="ba-reactors-dialog-title">リアクションした人</h2>' +
      '<button type="button" class="ba-reactors-dialog__close" aria-label="閉じる" data-reactors-close>' +
      '<i class="fa-solid fa-xmark" aria-hidden="true"></i></button></div>' +
      '<div class="ba-reactors-dialog__body" data-reactors-body></div>';
    dialog.addEventListener("click", function (event) {
      // 枠の外(背景)を押したときと、閉じるボタンで閉じる。
      if (event.target === dialog || (event.target.closest && event.target.closest("[data-reactors-close]"))) dialog.close();
    });
    document.body.appendChild(dialog);
    return dialog;
  }

  document.addEventListener("click", function (event) {
    var link = event.target.closest && event.target.closest("a[data-reaction-who]");
    if (!link || !window.fetch || typeof HTMLDialogElement !== "function") return;

    event.preventDefault();
    var box = ensureDialog();
    var body = box.querySelector("[data-reactors-body]");
    body.innerHTML = '<p class="ba-muted">読み込み中…</p>';
    if (!box.open) box.showModal();

    fetch(link.href, { credentials: "same-origin", headers: { Accept: "text/html", "X-Requested-With": "XMLHttpRequest" } })
      .then(function (response) {
        if (!response.ok || response.redirected) throw new Error("reactors failed");
        return response.text();
      })
      .then(function (html) {
        body.innerHTML = html;
      })
      .catch(function () {
        box.close();
        window.location.href = link.href;
      });
  });

  // Turbolinks の画面遷移でダイアログを残さない。
  document.addEventListener("turbolinks:before-cache", function () {
    if (dialog) {
      if (dialog.open) dialog.close();
      dialog.remove();
      dialog = null;
    }
  });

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
