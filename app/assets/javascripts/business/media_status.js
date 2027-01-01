// 投稿した動画・音声の「確認しています」を、サーバー側の確認(検証)が済んだら再生欄・理由の表示に差し替える。
// 確認はふつう数秒で済むが、表示は画面を開き直すまで変わらないため、終わっていないように見えるのを防ぐ。
// - 目印は app/views/business/chat/_media_item.html.haml の [data-business-media-status-url]
// - 間隔を空けながら問い合わせ、画面が隠れている間は問い合わせない。長く終わらないときは問い合わせをやめて、開き直しを案内する
(function () {
  'use strict';

  var DELAYS = [1, 2, 3, 5, 10, 15, 30, 60, 60, 60]; // 秒
  // 画面の保存(Turbolinks の戻る操作)に引き継がれないよう、要素の属性ではなくここで覚える。
  var watched = new WeakSet();

  document.addEventListener('turbolinks:load', function () {
    document.querySelectorAll('[data-business-media-status-url]').forEach(watch);
  });

  function watch(status) {
    if (!window.fetch || watched.has(status)) return;
    watched.add(status);
    var attempt = 0;

    function schedule() {
      if (attempt >= DELAYS.length) {
        status.textContent = '確認に時間がかかっています。しばらくしてから、画面を開き直してください。';
        return;
      }
      setTimeout(check, DELAYS[attempt] * 1000);
    }

    function check() {
      if (!document.body.contains(status)) return;
      if (document.visibilityState !== 'visible') {
        document.addEventListener('visibilitychange', check, { once: true });
        return;
      }
      attempt += 1;
      fetch(status.dataset.businessMediaStatusUrl, {
        credentials: 'same-origin', cache: 'no-store', headers: { Accept: 'text/html', 'X-Requested-With': 'XMLHttpRequest' }
      }).then(function (response) {
        var item = status.closest('li');
        if (response.status === 410 && item) { item.remove(); return null; }
        if (response.status === 404) return null;
        if (response.status !== 200 || response.redirected) { schedule(); return null; }
        return response.text().then(function (html) {
          var template = document.createElement('template');
          template.innerHTML = html.trim();
          if (item && template.content.firstElementChild) item.replaceWith(template.content.firstElementChild);
        });
      }).catch(schedule);
    }

    schedule();
  }
})();
