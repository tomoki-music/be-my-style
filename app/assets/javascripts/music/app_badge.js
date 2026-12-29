//= require app_launch_origin
'use strict';

// ホーム画面に追加した BeMyStyle(音楽側)のアイコンに、未読通知の件数を付ける(Badging API)。
// - 件数は音楽側の通知ベルと同じ。サーバーが body[data-music-app-badge] に入れる(NotificationsHelper#music_app_badge_data)。
//   NAKAMA の件数は business/app_badge.js が別の属性で扱い、ここでは混ぜない。
// - 画面を開くたび・アプリに戻るたび・開いている間は一定間隔で合わせる。0 件(既読化・ログアウト後)ならバッジを消す。
// - Web Push を購読した端末では、アプリを閉じている間も /public/sw.js が新着時に件数を反映する。
// - Badging API に対応しない環境・通知が許可されていない環境ではバッジは付かず、通知ベルはそのまま使える。
// - 「この端末で通知を受け取る」(マイページ・通知一覧、business/push_subscription.js)が OFF の間・通知が拒否されている間は、件数を付けずに消す。
//   設定はこの端末の localStorage にログイン会員ごと(body[data-music-app-badge-owner])に保存し、初期値は ON。
//   このスイッチをまだ操作していない会員には、以前の画面のバッジだけの設定(LEGACY_BADGE_PREFIX)を引き継ぐ。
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

  var SETTING_PREFIX = 'bemystyle:music-notifications:';
  var LEGACY_BADGE_PREFIX = 'bemystyle:music-app-badge:';

  // ログアウト中は件数が 0 なので、設定に関係なく消える。保存先が使えない端末では初期値(ON)として扱う。
  function read(key) {
    try {
      return window.localStorage.getItem(key);
    } catch (e) {
      return null;
    }
  }

  // 購読の途中で画面や会員が切り替わっても、操作した会員の設定だけを読み書きする。
  function currentPreference() {
    var owner = document.body && document.body.getAttribute('data-music-app-badge-owner');
    var key = SETTING_PREFIX + owner;
    return {
      // 'on' / 'off'。このスイッチをまだ操作していなければ null。
      saved: function () { return owner ? read(key) : null; },
      badgeEnabled: function () {
        return !owner || (read(key) || read(LEGACY_BADGE_PREFIX + owner)) !== 'off';
      },
      // null を渡すと、まだ操作していない状態に戻す。
      save: function (value) {
        if (!owner) return false;
        try {
          if (value === null) window.localStorage.removeItem(key);
          else window.localStorage.setItem(key, value);
          return true;
        } catch (e) {
          return false;
        }
      }
    };
  }
  window.BeMyStyleMusicNotificationPreference = currentPreference;

  function enabled() {
    if (window.Notification && window.Notification.permission === 'denied') return false;
    return currentPreference().badgeEnabled();
  }

  function closeMusicNotifications() {
    if (!navigator.serviceWorker || !navigator.serviceWorker.getRegistration) return;
    navigator.serviceWorker.getRegistration('/public/').then(function (registration) {
      if (!registration || !registration.getNotifications) return [];
      return registration.getNotifications({ tag: 'bemystyle-unread' });
    }).then(function (notifications) {
      notifications.forEach(function (notification) { notification.close(); });
    }).catch(function () {});
  }

  function apply(count, keepNotifications) {
    if (!window.BeMyStyleAppLaunch.canControlBadge('music') || !isFinite(count)) return;
    if (count === 0 && !keepNotifications) closeMusicNotifications();
    if (!supported()) return;

    var request = count > 0 && enabled() ? navigator.setAppBadge(count) : navigator.clearAppBadge();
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

    // 通知をオフにした端末では、表示中のプッシュ通知を残す。
    if (!enabled()) return apply(0, true);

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

  document.addEventListener('turbolinks:load', syncFromPage);
  document.addEventListener('visibilitychange', refreshFromServer);
  window.addEventListener('pageshow', function (event) { if (event.persisted) refreshFromServer(); });
  window.setInterval(refreshFromServer, POLL_INTERVAL_MS);
})();
