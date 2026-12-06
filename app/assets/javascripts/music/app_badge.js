//= require app_launch_origin
'use strict';

// ホーム画面に追加した BeMyStyle(音楽側)のアイコンに、未読通知の件数を付ける(Badging API)。
// - 件数は音楽側の通知ベルと同じ。サーバーが body[data-music-app-badge] に入れる(NotificationsHelper#music_app_badge_data)。
//   NAKAMA の件数は business/app_badge.js が別の属性で扱い、ここでは混ぜない。
// - 画面を開くたび・アプリに戻るたび・開いている間は一定間隔で合わせる。0 件(既読化・ログアウト後)ならバッジを消す。
// - 音楽側には Service Worker / Web Push が無いため、アプリを閉じている間は更新されない。
// - Badging API に対応しない環境・通知が許可されていない環境ではバッジは付かず、通知ベルはそのまま使える。
// - ホーム画面のアプリとして開いたウィンドウでは、起動元が BeMyStyle のときだけ付け・消しする(app_launch_origin.js)。
(function () {
  var POLL_INTERVAL_MS = 60000;
  // 画面が切り替わったら(ログアウト・別アカウントでのログインを含む)、前の画面で始めた取り直しの結果は捨てる。
  var generation = 0;

  function supported() {
    return typeof navigator !== 'undefined' &&
      typeof navigator.setAppBadge === 'function' &&
      typeof navigator.clearAppBadge === 'function';
  }

  function apply(count) {
    if (!window.BeMyStyleAppLaunch.canControlBadge('music') || !supported() || !isFinite(count)) return;

    var request = count > 0 ? navigator.setAppBadge(count) : navigator.clearAppBadge();
    // 通知が許可されていない・Web アプリとして開いていないなどで拒否されても、画面の操作には影響させない。
    if (request && typeof request.catch === 'function') request.catch(function () {});
  }

  function musicPage() {
    return !!(document.body && document.body.hasAttribute('data-music-app-badge'));
  }

  function syncFromPage() {
    generation += 1;
    if (!musicPage()) return;

    apply(parseInt(document.body.getAttribute('data-music-app-badge'), 10));
  }

  // 表示中の画面より新しい件数を取り直す(ログイン中だけ URL がある)。ログインが切れていたらバッジを消す。
  function refreshFromServer() {
    if (document.visibilityState !== 'visible' || !window.fetch || !musicPage()) return;

    var url = document.body.getAttribute('data-music-app-badge-url');
    if (!url) return;

    var requested = generation;
    fetch(url, { credentials: 'same-origin', headers: { Accept: 'application/json' }, cache: 'no-store' })
      .then(function (response) {
        if (response.status === 401) return { count: 0 };
        return response.ok ? response.json() : null;
      })
      .then(function (data) {
        if (requested !== generation) return;
        if (data && typeof data.count === 'number') apply(data.count);
      })
      .catch(function () {});
  }

  // 通知画面の「アイコンに未読件数を表示」(public/notifications/index)。許可は利用者がボタンを押したときだけ求める(iPhone の条件)。
  var TEXTS = {
    unsupported: 'この端末・ブラウザでは、アイコンに未読件数を表示できません（通知ベルはそのまま使えます）。iPhone はホーム画面に追加したアイコンから開いたときだけ使えます。',
    granted: '現在：アプリを開いている間、アイコンに未読件数を表示します。',
    denied: '現在：表示しない（通知が許可されていません）。端末の設定から BeMyStyle の通知を許可してください。',
    standby: '現在：表示しない（表示するには通知の許可が必要です）。'
  };

  function requestPermission() {
    return new Promise(function (resolve) {
      // 古い Safari はコールバック形式、新しいブラウザは Promise を返す。
      var result = window.Notification.requestPermission(resolve);
      if (result && typeof result.then === 'function') result.then(resolve, function () { resolve(window.Notification.permission); });
    });
  }

  function setupPermission() {
    var section = document.querySelector('[data-music-app-badge-permission]');
    if (!section || section.getAttribute('data-ready') === 'true') return;
    section.setAttribute('data-ready', 'true');

    var status = section.querySelector('[data-music-app-badge-status]');
    var button = section.querySelector('[data-music-app-badge-request]');
    var canAsk = supported() && window.Notification && typeof window.Notification.requestPermission === 'function';

    function render() {
      var permission = canAsk ? window.Notification.permission : null;
      if (!canAsk) status.textContent = TEXTS.unsupported;
      else if (permission === 'granted') status.textContent = TEXTS.granted;
      else if (permission === 'denied') status.textContent = TEXTS.denied;
      else status.textContent = TEXTS.standby;
      button.hidden = !(canAsk && permission === 'default');
    }

    render();
    if (!canAsk) return;

    button.addEventListener('click', function () {
      requestPermission().then(function () {
        render();
        syncFromPage();
      });
    });
  }

  document.addEventListener('turbolinks:load', function () {
    syncFromPage();
    setupPermission();
  });
  document.addEventListener('visibilitychange', refreshFromServer);
  window.addEventListener('pageshow', function (event) { if (event.persisted) refreshFromServer(); });
  window.setInterval(refreshFromServer, POLL_INTERVAL_MS);
})();
