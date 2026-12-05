//= require app_launch_origin
'use strict';

// ホーム画面に追加した NAKAMA のアイコンに、未読通知の件数を付ける(Badging API)。
// - 件数は画面内の通知ベルと同じ。サーバーが body[data-nakama-app-badge] に入れる(Business::AppBadgeHelper)。
// - 画面を開くたび・アプリに戻るたびに合わせる。0 件(既読化・ログアウト後)ならバッジを消す。
// - アプリを閉じている間の更新は Web Push(Service Worker /business/sw.js)が行う。購読は business/push_subscription.js。
// - 0 件になったら、表示中の NAKAMA の通知も閉じる(Android はアイコンの丸印が通知から付くため)。
// - Badging API に対応しない環境(Android の Chrome、通常のブラウザのタブなど)ではバッジは付けない。
// - ホーム画面のアプリとして開いたウィンドウでは、起動元が NAKAMA のときだけ付け・消しする(app_launch_origin.js)。
(function () {
  function supported() {
    return typeof navigator !== 'undefined' &&
      typeof navigator.setAppBadge === 'function' &&
      typeof navigator.clearAppBadge === 'function';
  }

  function apply(count) {
    if (!isFinite(count)) return;
    if (count === 0) closeShownNotifications();
    if (!window.BeMyStyleAppLaunch.canControlBadge('nakama') || !supported()) return;

    var request = count > 0 ? navigator.setAppBadge(count) : navigator.clearAppBadge();
    // 通知が許可されていない・Web アプリとして開いていないなどで拒否されても、画面の操作には影響させない。
    if (request && typeof request.catch === 'function') request.catch(function () {});
  }

  function closeShownNotifications() {
    if (!('serviceWorker' in navigator) || typeof navigator.serviceWorker.getRegistration !== 'function') return;

    navigator.serviceWorker.getRegistration('/business')
      .then(function (registration) { return registration && registration.getNotifications ? registration.getNotifications() : []; })
      .then(function (notifications) { notifications.forEach(function (notification) { notification.close(); }); })
      .catch(function () {});
  }

  function syncFromPage() {
    var body = document.body;
    if (!body || !body.hasAttribute('data-nakama-app-badge')) return;

    apply(parseInt(body.getAttribute('data-nakama-app-badge'), 10));
  }

  // バックグラウンドから戻ったとき、表示中の画面より新しい件数を取り直す(ログイン中だけ URL がある)。
  function refreshFromServer() {
    if (document.visibilityState !== 'visible' || !window.fetch) return;

    var url = document.body && document.body.getAttribute('data-nakama-app-badge-url');
    if (!url) return;

    fetch(url, { credentials: 'same-origin', headers: { Accept: 'application/json' }, cache: 'no-store' })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (data) { if (data && typeof data.count === 'number') apply(data.count); })
      .catch(function () {});
  }

  document.addEventListener('turbolinks:load', syncFromPage);
  document.addEventListener('visibilitychange', refreshFromServer);
})();
