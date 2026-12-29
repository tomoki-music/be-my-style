//= require app_launch_origin
'use strict';

// NAKAMA と音楽側で共通の端末登録。購読・解除には各画面が指定した scope の登録だけを使う。
// - Web Push に対応する環境: Service Worker(/business/sw.js または /public/sw.js)を登録し、ボタンで購読してサーバーに登録・解除する。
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
      if (!response.ok || response.redirected) throw new Error('request failed');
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

  // Turbolinks で別のアプリから移動したとき、serviceWorker.ready は移動元の登録を返し得る。
  function waitForActive(registration) {
    if (registration.active) return registration;
    var worker = registration.installing || registration.waiting;
    if (!worker) throw new Error('no worker');
    return new Promise(function (resolve, reject) {
      function check() {
        if (worker.state === 'activated') resolve(registration);
        else if (worker.state === 'redundant') reject(new Error('worker replaced'));
        else return;
        worker.removeEventListener('statechange', check);
      }
      worker.addEventListener('statechange', check);
      check();
    });
  }

  function setupPush(section, ui) {
    var music = section.hasAttribute('data-music-push');
    var badgeToggle = music && section.closest('[data-music-app-badge-permission]').querySelector('[data-music-app-badge-toggle]');
    var publicKey = section.getAttribute('data-push-public-key');
    var subscriptionUrl = section.getAttribute('data-push-subscription-url');
    var registered = section.getAttribute('data-push-registered') === 'true';
    var registration = null;

    function render(state) {
      var text = TEXTS[state];
      if (music && state === 'on') text = '現在：オン。アプリを閉じていても新着通知が届きます。';
      if (music && state === 'off') text = '現在：オフ。通知を受け取ると、閉じている間も未読件数を更新できます。';
      if (music && state === 'denied') text = '端末の設定からBeMyStyleの通知を許可してください。';
      ui.status.textContent = text;
      section.setAttribute('data-push-registered', String(registered));
      section.setAttribute('data-push-state', state);
      if (badgeToggle) badgeToggle.disabled = state === 'working';
      ui.subscribeButton.hidden = !(state === 'off' || state === 'failed');
      ui.unsubscribeButton.hidden = state !== 'on' && !(registered && state === 'failed');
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
      var payload = { subscription: subscription.toJSON() };
      if (badgeToggle) payload.badge_enabled = badgeToggle.checked;
      return sendJson(subscriptionUrl, 'POST', payload).then(function () {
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

    if (music) {
      section.saveBadgePreference = function (enabled) {
        if (!registered) return Promise.resolve();
        return sendJson(subscriptionUrl, 'PATCH', { badge_enabled: enabled });
      };
    }

    function registerWorker() {
      render('working');
      navigator.serviceWorker.register(section.getAttribute('data-service-worker-url'), { scope: section.getAttribute('data-service-worker-scope') })
        .then(waitForActive)
        .then(function (ready) {
          registration = ready;
          return renderCurrent();
        })
        .catch(fail);
    }
    registerWorker();

    ui.subscribeButton.addEventListener('click', function () {
      if (!registration) return registerWorker();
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
      if (!registration) return registerWorker();
      render('working');
      registration.pushManager.getSubscription()
        .then(function (subscription) {
          if (!subscription) return sendJson(subscriptionUrl, 'DELETE', {});
          return sendJson(subscriptionUrl, 'DELETE', { endpoint: subscription.endpoint })
            .then(function () { return subscription.unsubscribe(); });
        })
        .then(function () { registered = false; render('off'); refreshBadge(); })
        .catch(fail);
    });
  }

  function setup() {
    var section = document.querySelector('[data-app-badge-permission], [data-music-push]');
    if (!section || section.getAttribute('data-push-ready') === 'true') return;
    section.setAttribute('data-push-ready', 'true');

    var ui = {
      status: section.querySelector('[data-app-badge-status]'),
      subscribeButton: section.querySelector('[data-push-subscribe]'),
      unsubscribeButton: section.querySelector('[data-push-unsubscribe]'),
      badgeButton: section.querySelector('[data-app-badge-request]')
    };

    var music = section.hasAttribute('data-music-push');
    if (!window.BeMyStyleAppLaunch.canControlBadge(music ? 'music' : 'nakama')) {
      ui.status.textContent = (music ? 'BeMyStyle' : 'NAKAMA') + 'のアイコンから開いて設定してください。';
      return;
    }
    if (pushSupported() && section.getAttribute('data-push-public-key')) return setupPush(section, ui);
    if (music) return;
    if (badgeSupported() && window.Notification && typeof Notification.requestPermission === 'function') return setupBadgeOnly(ui);
  }

  document.addEventListener('turbolinks:before-cache', function () {
    var section = document.querySelector('[data-push-ready]');
    if (section) section.removeAttribute('data-push-ready');
  });
  document.addEventListener('turbolinks:load', setup);
})();
