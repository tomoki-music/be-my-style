'use strict';

// ホーム画面のアイコンから開いたウィンドウが、BeMyStyle(音楽側)と NAKAMA のどちらから起動したかを決める。
// 両アプリは同じ application.js・同じウィンドウ(Turbolinks)で行き来できるため、アイコンのバッジは
// 起動元と同じアプリだけが付け・消しする(music/app_badge.js, business/app_badge.js)。
// - 起動元はウィンドウごとの sessionStorage に覚え、画面移動・再読み込み・戻る・ログアウト/別アカウントでも変えない。
// - 最初の画面が転送(リダイレクト)の後だと、転送前の画面が分からない(音楽側から開いて /business に転送される等)。
//   そのときや、最初の画面の読み込み方が分からないときは 'unknown' とし、どちらのアプリもバッジを触らない。
// - ホーム画面のアプリでない(通常のブラウザのタブ)ときは 'browser' とし、これまでどおり各画面の処理に任せる。
(function () {
  if (window.BeMyStyleAppLaunch) return;

  var STORAGE_KEY = 'bemystyle:launched-app';
  var KNOWN = { music: true, nakama: true, unknown: true };

  function standalone() {
    return (window.matchMedia && window.matchMedia('(display-mode: standalone)').matches) ||
      window.navigator.standalone === true;
  }

  function appForPath(pathname) {
    return pathname === '/business' || pathname.indexOf('/business/') === 0 ? 'nakama' : 'music';
  }

  // この画面が、転送なしで直接開かれた最初の画面なら、その画面のアプリ。判断できなければ 'unknown'。
  function detectFromFirstPage() {
    var entry = window.performance && typeof window.performance.getEntriesByType === 'function' &&
      window.performance.getEntriesByType('navigation')[0];
    if (!entry || entry.type !== 'navigate' || entry.redirectCount !== 0) return 'unknown';

    return appForPath(window.location.pathname);
  }

  function detect() {
    if (!standalone()) return 'browser';

    try {
      var saved = window.sessionStorage.getItem(STORAGE_KEY);
      if (KNOWN[saved]) return saved;

      var app = detectFromFirstPage();
      window.sessionStorage.setItem(STORAGE_KEY, app);
      return app;
    } catch (e) {
      // 覚えておけない環境では、画面を移るたびに起動元が変わりうるため触らない。
      return 'unknown';
    }
  }

  var origin = detect();

  window.BeMyStyleAppLaunch = {
    origin: origin,
    // app: 'music' または 'nakama'。そのアプリの処理がアイコンのバッジを付け・消ししてよいか。
    canControlBadge: function (app) {
      return origin === 'browser' || origin === app;
    }
  };
})();
