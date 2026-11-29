'use strict';

// 通知設定の「この端末への通知（ホーム画面アイコン）」(business/notification_settings/show)。
// - Web Push に対応する環境: Service Worker(/business/sw.js)を登録し、ボタンで購読してサーバーに登録・解除する。
//   iPhone は iOS 16.4 以降で、ホーム画面に追加したアイコンから開いたときだけ使える(Safari のタブでは使えない)。
// - Push は使えないが Badging API は使える環境、または VAPID の公開鍵が未設定のとき: 通知の許可だけ求める(開いている間の未読数)。
// - どちらも使えない環境: 画面に出している「使えません」の文のまま、何もしない。
// 許可・購読はユーザーの操作(ボタン)からだけ求める(iPhone の条件)。
(function () {
  var TEXTS = {
    on: '現在：オン（この端末に通知が届き、アイコンに未読の数が付きます）',
    off: '現在：オフ',
    denied: '現在：オフ（通知が許可されていません）。端末の設定から NAKAMA の通知を許可してください（iPhone：設定 → 通知 → NAKAMA）。',
    working: '設定しています…',
    failed: '設定できませんでした。時間をおいてもう一度お試しください。',
    badgeGranted: '現在：アプリを開いている間、アイコンに未読の数を表示します（通知は許可されています）',
    badgeDefault: '現在：表示しない（通知の許可が必要です）'
  };

  function badgeSupported() {
    return typeof navigator.setAppBadge === 'function' && typeof navigator.clearAppBadge === 'function';
  }

  function pushSupported() {
    return 'serviceWorker' in navigator && 'PushManager' in window && !!window.Notification;
  }

  function csrfToken() {
    var meta = document.querySelector('meta[name="csrf-token"]');
    return meta ? meta.getAttribute('content') : '';
  }

  function keyToBytes(base64url) {
    var base64 = (base64url + '='.repeat((4 - (base64url.length % 4)) % 4)).replace(/-/g, '+').replace(/_/g, '/');
    var raw = window.atob(base64);
    var bytes = new Uint8Array(raw.length);
    for (var i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    return bytes;
  }

  function sendJson(url, method, payload) {
    return fetch(url, {
      method: method,
      credentials: 'same-origin',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-Token': csrfToken() },
      body: JSON.stringify(payload)
    }).then(function (response) {
      if (!response.ok) throw new Error('request failed');
      return response;
    });
  }

  function requestPermission() {
    return new Promise(function (resolve) {
      // 古い Safari はコールバック形式、新しいブラウザは Promise を返す。
      var result = Notification.requestPermission(resolve);
      if (result && typeof result.then === 'function') result.then(resolve, function () { resolve(Notification.permission); });
    });
  }

  function refreshBadge() {
    document.dispatchEvent(new Event('visibilitychange'));
  }

  function setupBadgeOnly(ui) {
    function render() {
      var permission = Notification.permission;
      ui.status.textContent = permission === 'granted' ? TEXTS.badgeGranted : (permission === 'denied' ? TEXTS.denied : TEXTS.badgeDefault);
      ui.badgeButton.hidden = permission !== 'default';
    }

    render();
    ui.badgeButton.addEventListener('click', function () {
      requestPermission().then(function () { render(); refreshBadge(); });
    });
  }

  function setupPush(section, ui) {
    var publicKey = section.getAttribute('data-push-public-key');
    var subscriptionUrl = section.getAttribute('data-push-subscription-url');
    var registered = section.getAttribute('data-push-registered') === 'true';
    var registration = null;

    function render(state) {
      ui.status.textContent = TEXTS[state];
      ui.subscribeButton.hidden = !(state === 'off' || state === 'failed');
      ui.unsubscribeButton.hidden = state !== 'on';
      ui.subscribeButton.disabled = state === 'working';
    }

    function renderCurrent() {
      if (Notification.permission === 'denied') return render('denied');
      if (!registration) return render('off');

      return registration.pushManager.getSubscription().then(function (subscription) {
        render(subscription && registered ? 'on' : 'off');
      });
    }

    function save(subscription) {
      return sendJson(subscriptionUrl, 'POST', { subscription: subscription.toJSON() }).then(function () {
        registered = true;
        render('on');
        refreshBadge();
      });
    }

    // 別の鍵で購読済み(鍵を入れ替えた後など)なら、古い購読を外して購読し直す。
    function subscribe() {
      var options = { userVisibleOnly: true, applicationServerKey: keyToBytes(publicKey) };
      return registration.pushManager.subscribe(options).catch(function (error) {
        if (!error || error.name !== 'InvalidStateError') throw error;
        return registration.pushManager.getSubscription()
          .then(function (old) { return old ? old.unsubscribe() : null; })
          .then(function () { return registration.pushManager.subscribe(options); });
      });
    }

    function fail() {
      render(Notification.permission === 'denied' ? 'denied' : 'failed');
    }

    render('off');
    navigator.serviceWorker.register(section.getAttribute('data-service-worker-url'), { scope: section.getAttribute('data-service-worker-scope') })
      .then(function () { return navigator.serviceWorker.ready; })
      .then(function (ready) { registration = ready; return renderCurrent(); })
      .catch(function () { render('failed'); });

    ui.subscribeButton.addEventListener('click', function () {
      if (!registration) return fail();
      render('working');
      // 許可・購読はボタンの操作の中で直接求める(iPhone はユーザーの操作からしか求められない)。許可がまだなら先に許可を求める。
      var subscribing = Notification.permission === 'granted'
        ? subscribe()
        : requestPermission().then(function (result) {
          if (result !== 'granted') throw new Error('not granted');
          return subscribe();
        });
      subscribing.then(save).catch(fail);
    });

    ui.unsubscribeButton.addEventListener('click', function () {
      if (!registration) return;
      render('working');
      registration.pushManager.getSubscription()
        .then(function (subscription) {
          if (!subscription) return null;
          return sendJson(subscriptionUrl, 'DELETE', { endpoint: subscription.endpoint })
            .then(function () { return subscription.unsubscribe(); });
        })
        .then(function () { registered = false; render('off'); })
        .catch(fail);
    });
  }

  function setup() {
    var section = document.querySelector('[data-app-badge-permission]');
    if (!section || section.getAttribute('data-push-ready') === 'true') return;
    section.setAttribute('data-push-ready', 'true');

    var ui = {
      status: section.querySelector('[data-app-badge-status]'),
      subscribeButton: section.querySelector('[data-push-subscribe]'),
      unsubscribeButton: section.querySelector('[data-push-unsubscribe]'),
      badgeButton: section.querySelector('[data-app-badge-request]')
    };

    if (pushSupported() && section.getAttribute('data-push-public-key')) return setupPush(section, ui);
    if (badgeSupported() && window.Notification && typeof Notification.requestPermission === 'function') return setupBadgeOnly(ui);
  }

  document.addEventListener('turbolinks:load', setup);
})();
