//= require app_launch_origin
'use strict';

// ホーム画面に追加した BeMyStyle(音楽側)のアイコンに、未読通知の件数を付ける(Badging API)。
// - 件数は音楽側の通知ベルと同じ。サーバーが body[data-music-app-badge] に入れる(NotificationsHelper#music_app_badge_data)。
//   NAKAMA の件数は business/app_badge.js が別の属性で扱い、ここでは混ぜない。
// - 画面を開くたび・アプリに戻るたび・開いている間は一定間隔で合わせる。0 件(既読化・ログアウト後)ならバッジを消す。
// - Web Push を購読した端末では、アプリを閉じている間も /public/sw.js が新着時に件数を反映する。
// - Badging API に対応しない環境・通知が許可されていない環境ではバッジは付かず、通知ベルはそのまま使える。
// - 「ホーム画面アイコンに未読件数を表示」(マイページ・通知一覧)が OFF の間は、件数を付けずに消す。
//   設定はこの端末の localStorage にログイン会員ごと(body[data-music-app-badge-owner])に保存し、初期値は ON。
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

  var SETTING_PREFIX = 'bemystyle:music-app-badge:';

  function settingKey() {
    var owner = document.body && document.body.getAttribute('data-music-app-badge-owner');
    return owner ? SETTING_PREFIX + owner : null;
  }

  // ログアウト中は件数が 0 なので、設定に関係なく消える。保存先が使えない端末では初期値(ON)として扱う。
  function enabled() {
    var key = settingKey();
    if (!key) return true;
    try {
      return window.localStorage.getItem(key) !== 'off';
    } catch (e) {
      return true;
    }
  }

  function saveEnabled(value) {
    var key = settingKey();
    if (!key) return false;
    try {
      window.localStorage.setItem(key, value ? 'on' : 'off');
      return true;
    } catch (e) {
      return false;
    }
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

    // バッジをオフにした端末では、表示中のプッシュ通知を残す。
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

  // 「ホーム画面アイコンに未読件数を表示」(public/notifications/_app_badge_setting)。
  // スイッチはアプリ側の ON/OFF、ボタンは iPhone 側の通知許可。許可は利用者がボタンを押したときだけ求める(iPhone の条件)。
  // どちらの操作でも通知は既読にしない(件数の取り直しだけ)。
  var TEXTS = {
    off: '現在：オフ（アイコンに未読件数を表示しません）。',
    unsupported: '現在：オン。ただし、この端末・ブラウザではアイコンに未読件数を表示できません（通知ベルはそのまま使えます）。iPhone はホーム画面に追加したアイコンから開いたときだけ使えます。',
    granted: '現在：オン（アプリを開いている間、アイコンに未読件数を表示します）。',
    denied: '現在：オン。ただし iPhone の通知が許可されていないため表示されません。設定アプリの「通知」から BeMyStyle を許可してください。',
    standby: '現在：オン（iPhone の許可待ち）。表示するには下のボタンから許可してください。',
    unsaved: 'この端末では設定を保存できませんでした。'
  };

  function canAsk() {
    return supported() && !!window.Notification && typeof window.Notification.requestPermission === 'function';
  }

  function requestPermission() {
    return new Promise(function (resolve) {
      // 古い Safari はコールバック形式、新しいブラウザは Promise を返す。
      var result = window.Notification.requestPermission(resolve);
      if (result && typeof result.then === 'function') result.then(resolve, function () { resolve(window.Notification.permission); });
    });
  }

  function settingState() {
    if (!enabled()) return 'off';
    if (!canAsk()) return 'unsupported';
    var permission = window.Notification.permission;
    if (permission === 'granted') return 'granted';
    if (permission === 'denied') return 'denied';
    return 'standby';
  }

  function renderSetting(section) {
    var state = settingState();
    section.setAttribute('data-state', state);
    section.querySelector('[data-music-app-badge-toggle]').checked = state !== 'off';
    var subscribed = section.querySelector('[data-music-push][data-push-registered="true"]');
    section.querySelector('[data-music-app-badge-status]').textContent = state === 'granted' && subscribed
      ? '現在：オン。新着通知が届くと未読件数を更新します。' : TEXTS[state];
    section.querySelector('[data-music-app-badge-request]').hidden = state !== 'standby';
  }

  function settingSections() {
    return Array.prototype.slice.call(document.querySelectorAll('[data-music-app-badge-permission]'));
  }

  function renderSettings() {
    settingSections().forEach(function (section) { if (section.__musicAppBadgeReady) renderSetting(section); });
  }

  // 今の未読数をすぐ反映する(画面の値 → サーバーの最新の値)。
  function applyCurrent() {
    syncFromPage();
    refreshFromServer();
  }

  function setupSetting(section) {
    // Turbolinks のキャッシュから戻った画面は複製でイベントが外れているため、要素自体の印で付け直しを判断する。
    if (section.__musicAppBadgeReady) return;
    section.__musicAppBadgeReady = true;

    var toggle = section.querySelector('[data-music-app-badge-toggle]');
    var button = section.querySelector('[data-music-app-badge-request]');
    var status = section.querySelector('[data-music-app-badge-status]');
    var push = section.querySelector('[data-music-push]');
    toggle.disabled = !settingKey() || !!(push && push.getAttribute('data-push-state') === 'working');

    toggle.addEventListener('change', function () {
      var previous = enabled();
      var value = toggle.checked;
      if (!saveEnabled(value)) {
        renderSetting(section);
        status.textContent = TEXTS.unsaved;
        return;
      }
      renderSettings();
      if (value) applyCurrent();
      else apply(0, true);
      if (!push || !push.saveBadgePreference) return;

      var key = settingKey();
      toggle.disabled = true;
      push.saveBadgePreference(value).catch(function () {
        if (settingKey() !== key) return;
        saveEnabled(previous);
        renderSetting(section);
        status.textContent = TEXTS.unsaved;
        applyCurrent();
      }).then(function () { toggle.disabled = false; });
    });

    button.addEventListener('click', function () {
      if (!canAsk()) return;
      requestPermission().then(function () {
        renderSettings();
        applyCurrent();
      });
    });

    renderSetting(section);
  }

  document.addEventListener('turbolinks:load', function () {
    syncFromPage();
    settingSections().forEach(setupSetting);
  });
  // 設定アプリで通知の許可を変えて戻ってきたときにも、表示を合わせる。
  document.addEventListener('visibilitychange', function () {
    renderSettings();
    refreshFromServer();
  });
  window.addEventListener('pageshow', function (event) { if (event.persisted) refreshFromServer(); });
  window.setInterval(refreshFromServer, POLL_INTERVAL_MS);
})();
