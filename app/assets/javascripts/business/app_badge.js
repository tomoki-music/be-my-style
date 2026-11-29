'use strict';

// ホーム画面に追加した NAKAMA のアイコンに、未読通知の件数を付ける(Badging API)。
// - 件数は画面内の通知ベルと同じ。サーバーが body[data-nakama-app-badge] に入れる(Business::AppBadgeHelper)。
// - 画面を開くたび・アプリに戻るたびに合わせる。0 件(既読化・ログアウト後)ならバッジを消す。
// - アプリを閉じている間の更新は Web Push が必要で、ここでは扱わない。
// - Badging API に対応しない環境(Android の Chrome、通常のブラウザのタブなど)では何もしない。
(function () {
  function supported() {
    return typeof navigator !== 'undefined' &&
      typeof navigator.setAppBadge === 'function' &&
      typeof navigator.clearAppBadge === 'function';
  }

  function apply(count) {
    if (!supported() || !isFinite(count)) return;

    var request = count > 0 ? navigator.setAppBadge(count) : navigator.clearAppBadge();
    // 通知が許可されていない・Web アプリとして開いていないなどで拒否されても、画面の操作には影響させない。
    if (request && typeof request.catch === 'function') request.catch(function () {});
  }

  function syncFromPage() {
    var body = document.body;
    if (!body || !body.hasAttribute('data-nakama-app-badge')) return;

    apply(parseInt(body.getAttribute('data-nakama-app-badge'), 10));
  }

  // バックグラウンドから戻ったとき、表示中の画面より新しい件数を取り直す(ログイン中だけ URL がある)。
  function refreshFromServer() {
    if (!supported() || document.visibilityState !== 'visible' || !window.fetch) return;

    var url = document.body && document.body.getAttribute('data-nakama-app-badge-url');
    if (!url) return;

    fetch(url, { credentials: 'same-origin', headers: { Accept: 'application/json' }, cache: 'no-store' })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (data) { if (data && typeof data.count === 'number') apply(data.count); })
      .catch(function () {});
  }

  // 通知設定の「ホーム画面アイコンの未読数」。iPhone は通知を許可するまで数字を表示しないため、ここから許可を求める。
  var PERMISSION_TEXTS = {
    granted: '現在：表示する（通知は許可されています）',
    denied: '現在：表示しない（通知が許可されていません）。端末の設定から NAKAMA の通知を許可してください（iPhone：設定 → 通知 → NAKAMA）。',
    default: '現在：表示しない（通知の許可が必要です）'
  };

  function setupPermissionSection() {
    var section = document.querySelector('[data-app-badge-permission]');
    if (!section || !supported() || !window.Notification || typeof Notification.requestPermission !== 'function') return;

    var status = section.querySelector('[data-app-badge-status]');
    var button = section.querySelector('[data-app-badge-request]');
    function render() {
      var permission = Notification.permission;
      status.textContent = PERMISSION_TEXTS[permission] || PERMISSION_TEXTS.default;
      button.hidden = permission !== 'default';
    }

    render();
    section.hidden = false;
    button.addEventListener('click', function () {
      // 古い Safari はコールバック形式、新しいブラウザは Promise を返す。
      var done = function () { render(); syncFromPage(); };
      var result = Notification.requestPermission(done);
      if (result && typeof result.then === 'function') result.then(done, done);
    });
  }

  document.addEventListener('turbolinks:load', syncFromPage);
  document.addEventListener('turbolinks:load', setupPermissionSection);
  document.addEventListener('visibilitychange', refreshFromServer);
})();
