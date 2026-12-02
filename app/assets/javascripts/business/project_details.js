'use strict';

// プロジェクト詳細の「詳細を見る」(details)。URL の # が折りたたみの中(#about など)を指すときは開いてから移動する。
(function () {
  function openForHash() {
    if (!window.location.hash) return;
    var target;
    try {
      target = document.querySelector(window.location.hash);
    } catch (e) {
      return;
    }
    var details = target && target.closest('details[data-open-on-hash]');
    if (!details || details.open) return;
    details.open = true;
    target.scrollIntoView();
  }

  document.addEventListener('turbolinks:load', openForHash);
  window.addEventListener('hashchange', openForHash);
})();
