'use strict';

// NAKAMA の「詳細」ボタン(スレッド一覧の各項目・プロジェクトのメンバー)。
// <button data-ba-disclosure aria-expanded="false" aria-controls="ID"> を押すと #ID の hidden を切り替える。
// button 要素なので Enter / Space でも動き、読み上げには aria-expanded で開閉状態が伝わる。
(function () {
  document.addEventListener('click', function (event) {
    var button = event.target.closest && event.target.closest('[data-ba-disclosure]');
    if (!button) return;

    var panel = document.getElementById(button.getAttribute('aria-controls'));
    if (!panel) return;

    event.preventDefault();
    var expanded = button.getAttribute('aria-expanded') === 'true';
    button.setAttribute('aria-expanded', expanded ? 'false' : 'true');
    panel.hidden = expanded;
  });
})();
