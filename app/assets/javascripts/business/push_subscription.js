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

  // 音楽側は1つのスイッチで購読とバッジをまとめて扱う。checked は、実際に受け取れる(または許可・登録待ちの)ときだけ true。
  var MUSIC_STATES = {
    on: { checked: true, text: '現在：オン。アプリを閉じていても新着通知が届きます。' },
    onWithoutBadge: { checked: true, text: '現在：オン。新着通知は届きますが、以前の設定によりアイコンの未読件数は表示していません。表示するには、スイッチを一度オフにしてからオンにしてください。' },
    off: { checked: false, text: '現在：オフ。通知は届かず、アイコンの未読件数も表示しません。' },
    permission: { checked: true, text: '通知の許可待ちです。まだ通知は届きません。下のボタンから許可してください。', button: '通知を許可する' },
    registration: { checked: true, text: '登録待ちです。まだ通知は届きません。下のボタンから受け取りを始めてください。', button: '通知の受け取りを始める' },
    denied: { checked: false, text: '通知が許可されていないため届きません。端末の設定からBeMyStyleの通知を許可したあと、このスイッチをオンにしてください。' },
    failed: { checked: false, text: '通知を登録できませんでした。時間をおいてもう一度お試しください。' },
    offFailed: { checked: true, text: 'オフにできませんでした。時間をおいてもう一度お試しください。' },
    checkFailed: { checked: true, text: '通知の設定を確認できませんでした。時間をおいて開き直してください。' },
    unsaved: { checked: true, text: 'この端末では設定を保存できませんでした。' },
    unsupported: { checked: false, locked: true, text: 'この端末・ブラウザでは通知を受け取れません。iPhoneではホーム画面に追加したBeMyStyleから開いてください。' },
    otherApp: { locked: true, text: 'BeMyStyleのアイコンから開いて設定してください。' },
    working: { locked: true, text: TEXTS.working }
  };

  function renderMusic(section, ui, state) {
    var view = MUSIC_STATES[state];
    section.setAttribute('data-push-state', state);
    ui.status.textContent = view.text;
    if (view.checked !== undefined) ui.toggle.checked = view.checked;
    ui.toggle.disabled = !!view.locked;
    ui.subscribeButton.hidden = !view.button;
    if (view.button) ui.subscribeButton.textContent = view.button;
  }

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
    var preference = music && window.BeMyStyleMusicNotificationPreference();
    var publicKey = section.getAttribute('data-push-public-key');
    var subscriptionUrl = section.getAttribute('data-push-subscription-url');
    var registered = section.getAttribute('data-push-registered') === 'true';
    var registration = null;
    // 操作を始めたら、その前に始めた状態確認の結果は捨てる。
    var operation = 0;

    function render(state) {
      section.setAttribute('data-push-registered', String(registered));
      if (music) return renderMusic(section, ui, state);

      ui.status.textContent = TEXTS[state];
      section.setAttribute('data-push-state', state);
      ui.subscribeButton.hidden = !(state === 'off' || state === 'failed');
      ui.unsubscribeButton.hidden = state !== 'on' && !(registered && state === 'failed');
      ui.subscribeButton.disabled = state === 'working';
    }

    // 購読していない端末の表示。以前の画面でバッジをオフにして購読もしていない端末は、オフのままにする。
    function renderUnsubscribed() {
      if (!music || !preference.badgeEnabled()) return render('off');
      render(Notification.permission === 'granted' ? 'registration' : 'permission');
    }

    function renderCurrent() {
      if (Notification.permission === 'denied') return render('denied');
      if (music && preference.saved() === 'off') {
        return registered ? turnOff().catch(function () { render('offFailed'); }) : render('off');
      }
      if (!registration) return render('off');

      var started = operation;
      return registration.pushManager.getSubscription().then(function (subscription) {
        if (started !== operation) return;
        if (!subscription || !registered) return renderUnsubscribed();
        render(music && !preference.badgeEnabled() ? 'onWithoutBadge' : 'on');
      });
    }

    function save(subscription) {
      return sendJson(subscriptionUrl, 'POST', { subscription: subscription.toJSON() }).catch(function (error) {
        if (!music) throw error;
        // 登録の結果が分からないまま通知だけ届く状態を残さない。
        return subscription.unsubscribe().catch(function () {}).then(function () { throw error; });
      }).then(function () {
        registered = true;
        if (music) preference.save('on');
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
      // スイッチがオフに戻るので、バッジも消し、本人がオンにし直すまで付けない。
      if (music) preference.save('off');
      render(Notification.permission === 'denied' ? 'denied' : 'failed');
      if (music) refreshBadge();
    }

    // 画面を開いたときの確認の失敗は本人の操作ではないため、音楽側では設定を変えない。
    function checkFailed() {
      if (!music) return fail();
      if (Notification.permission === 'denied') return render('denied');
      if (registered) return render('checkFailed');
      renderUnsubscribed();
    }

    // 音楽側のオフ。サーバーの登録を外せた時点で通知は届かないため、端末側の解除の失敗ではオンに戻さない。
    function turnOff() {
      operation += 1;
      render('working');
      refreshBadge();
      return Promise.resolve(registration && registration.pushManager.getSubscription()).then(function (subscription) {
        return sendJson(subscriptionUrl, 'DELETE', subscription ? { endpoint: subscription.endpoint } : {})
          .then(function () { return subscription && subscription.unsubscribe().catch(function () {}); });
      }).then(function () {
        registered = false;
        render('off');
        refreshBadge();
      });
    }

    function registerWorker() {
      render('working');
      return navigator.serviceWorker.register(section.getAttribute('data-service-worker-url'), { scope: section.getAttribute('data-service-worker-scope') })
        .then(waitForActive)
        .then(function (ready) {
          registration = ready;
          return renderCurrent();
        })
        .catch(checkFailed);
    }
    registerWorker();

    function startSubscribing() {
      if (!registration) {
        return registerWorker().then(function () {
          if (music) return registration ? startSubscribing() : fail();
        });
      }
      operation += 1;
      render('working');
      // 許可・購読はボタンの操作の中で直接求める(iPhone はユーザーの操作からしか求められない)。許可がまだなら先に許可を求める。
      var subscribing = Notification.permission === 'granted'
        ? subscribe()
        : requestPermission().then(function (result) {
          if (result !== 'granted') throw new Error('not granted');
          return subscribe();
        });
      subscribing.then(save).catch(fail);
    }
    ui.subscribeButton.addEventListener('click', startSubscribing);

    if (music) {
      section.refreshPushState = renderCurrent;
      ui.toggle.addEventListener('change', function () {
        if (ui.toggle.checked) return startSubscribing();
        var previous = preference.saved();
        if (!preference.save('off')) return render('unsaved');

        turnOff().catch(function () {
          preference.save(previous);
          render('offFailed');
          refreshBadge();
        });
      });
      return;
    }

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
      toggle: section.querySelector('[data-push-toggle]'),
      subscribeButton: section.querySelector('[data-push-subscribe]'),
      unsubscribeButton: section.querySelector('[data-push-unsubscribe]'),
      badgeButton: section.querySelector('[data-app-badge-request]')
    };

    var music = section.hasAttribute('data-music-push');
    if (!window.BeMyStyleAppLaunch.canControlBadge(music ? 'music' : 'nakama')) {
      if (music) {
        ui.toggle.checked = section.getAttribute('data-push-registered') === 'true';
        return renderMusic(section, ui, 'otherApp');
      }
      ui.status.textContent = 'NAKAMAのアイコンから開いて設定してください。';
      return;
    }
    if (pushSupported() && section.getAttribute('data-push-public-key')) return setupPush(section, ui);
    if (music) return renderMusic(section, ui, 'unsupported');
    if (badgeSupported() && window.Notification && typeof Notification.requestPermission === 'function') return setupBadgeOnly(ui);
  }

  document.addEventListener('turbolinks:before-cache', function () {
    var section = document.querySelector('[data-push-ready]');
    if (section) section.removeAttribute('data-push-ready');
  });
  document.addEventListener('turbolinks:load', setup);
  // 端末の設定で通知の許可を変えて戻ってきたときに、音楽側の表示を合わせる。
  document.addEventListener('visibilitychange', function () {
    var section = document.querySelector('[data-music-push]');
    if (document.visibilityState !== 'visible' || !section || !section.refreshPushState) return;
    // 操作の結果(失敗の文)は、refreshBadge の合図では消さない。
    if (['on', 'onWithoutBadge', 'permission', 'registration', 'denied'].indexOf(section.getAttribute('data-push-state')) !== -1) section.refreshPushState();
  });
})();
