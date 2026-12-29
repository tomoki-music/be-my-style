require "rails_helper"

# 「この端末で通知を受け取る」(マイページ・通知一覧、business/push_subscription.js と music/app_badge.js)を実ブラウザで確認する。
# Service Worker(/public/sw.js)とサーバーへの登録・解除は本物を使い、ホーム画面のアプリとして開いた状態・通知の許可・
# Push サービスへの購読・Badging API だけを、画面のスクリプトより先に差し替える。差し替えの状態はページを移っても残るよう sessionStorage に置く。
# 設定そのものは本物と同じ localStorage に保存される。実機の通知とアイコン表示はこの spec では確認できない。
RSpec.describe "BeMyStyle の通知の設定(購読とアイコンの未読件数)", type: :system, js: true do
  let(:customer) { create(:customer, name: "設定する人") }
  let(:other) { create(:customer, name: "別の会員") }
  let(:sender) { create(:customer, name: "送った人") }

  MUSIC_PUSH_STUB = <<~JS.freeze
    (function () {
      var store = window.sessionStorage;
      var log = function (entry) {
        var calls = JSON.parse(store.getItem('__badgeCalls') || '[]');
        calls.push(entry);
        store.setItem('__badgeCalls', JSON.stringify(calls));
      };
      var originalMatchMedia = window.matchMedia.bind(window);
      window.matchMedia = function (query) {
        if (query === '(display-mode: standalone)') return { matches: true, media: query, addListener: function () {}, removeListener: function () {} };
        return originalMatchMedia(query);
      };
      Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: function (n) { log(['set', n]); return Promise.resolve(); } });
      Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: function () { log(['clear']); return Promise.resolve(); } });

      var notification = { requestPermission: function () {
        store.setItem('__requests', String(Number(store.getItem('__requests') || 0) + 1));
        if (store.getItem('__permission') === 'default') store.setItem('__permission', store.getItem('__answer') || 'granted');
        return Promise.resolve(notification.permission);
      } };
      Object.defineProperty(notification, 'permission', { get: function () { return store.getItem('__permission'); } });
      Object.defineProperty(window, 'Notification', { configurable: true, value: notification });

      if (store.getItem('__noPush')) { delete window.PushManager; return; }
      var subscription = function () {
        var json = JSON.parse(store.getItem('__keys'));
        return {
          endpoint: json.endpoint,
          toJSON: function () { return json; },
          unsubscribe: function () { store.removeItem('__subscribed'); return Promise.resolve(true); }
        };
      };
      PushManager.prototype.getSubscription = function () { return Promise.resolve(store.getItem('__subscribed') ? subscription() : null); };
      PushManager.prototype.subscribe = function () { store.setItem('__subscribed', 'true'); return Promise.resolve(subscription()); };

      var originalFetch = window.fetch.bind(window);
      window.fetch = function (url, options) {
        if (options && options.method === store.getItem('__failMethod')) return Promise.resolve(new Response('', { status: 500 }));
        return originalFetch(url, options);
      };
    })();
  JS

  before do
    stub_business_web_push_env
    2.times { Notification.create!(visitor: sender, visited: customer, action: "chat") }
    sign_in_as(customer)
  end

  after do
    page.execute_script("localStorage.clear(); sessionStorage.clear()")
    page.driver.browser.execute_cdp("Page.removeScriptToEvaluateOnNewDocument", identifier: @stub_id) if @stub_id
  end

  def sign_in_as(target)
    visit new_customer_session_path
    fill_in "customer_email", with: target.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  def launch_app_at(path, permission: "default", **state)
    @stub_id ||= page.driver.browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: MUSIC_PUSH_STUB)["identifier"]
    subscription = { endpoint: BusinessWebPushHelpers::APPLE_ENDPOINT, keys: browser_push_keys }
    page.execute_script("sessionStorage.clear()")
    store(keys: subscription.to_json, permission: permission, **state)
    visit path
  end

  def store(**state)
    state.each { |key, value| page.execute_script("sessionStorage.setItem('__' + arguments[0], arguments[1])", key, value) }
  end

  def badge_calls
    page.evaluate_script("JSON.parse(sessionStorage.getItem('__badgeCalls') || '[]')")
  end

  def reset_badge_calls
    page.execute_script("sessionStorage.removeItem('__badgeCalls')")
  end

  def permission_requests
    page.evaluate_script("Number(sessionStorage.getItem('__requests') || 0)")
  end

  def browser_subscribed?
    page.evaluate_script("!!sessionStorage.getItem('__subscribed')")
  end

  def toggle_switch
    find("label", text: "この端末で通知を受け取る").click
  end

  def expect_state(state, on:)
    expect(page).to have_css("[data-music-push][data-push-state='#{state}']", wait: 10)
    expect(find("#music-notifications-enabled", visible: :all).checked?).to be on
  end

  def expect_last_badge(call)
    page.document.synchronize(5, errors: [Capybara::ExpectationNotMet]) do
      raise Capybara::ExpectationNotMet, badge_calls.inspect unless badge_calls.last == call
    end
  end

  def back_to_app
    page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")
  end

  it "初期値はONの許可待ち。許可で購読とバッジを始め、OFFで両方を止め、再ONで最新の未読件数を付ける" do
    launch_app_at public_customer_path(customer)
    expect_state "permission", on: true
    expect(page).to have_text("通知の許可待ちです。まだ通知は届きません。")
    expect(permission_requests).to eq 0

    click_button "通知を許可する"
    expect_state "on", on: true
    expect(page).to have_no_button("通知を許可する")
    expect(permission_requests).to eq 1
    expect(customer.music_push_subscriptions.pluck(:badge_enabled)).to eq [true]
    expect(customer.business_push_subscriptions).to be_empty
    expect_last_badge ["set", 2]

    toggle_switch
    expect_state "off", on: false
    expect(customer.music_push_subscriptions.reload).to be_empty
    expect(browser_subscribed?).to be false
    expect_last_badge ["clear"]

    # 新着が来ても、画面の移動・復帰では付けず、別の画面でもOFFのまま。
    reset_badge_calls
    Notification.create!(visitor: sender, visited: customer, action: "chat")
    visit public_events_path
    back_to_app
    visit public_customer_path(customer)
    expect_state "off", on: false
    expect(page).to have_no_button("通知を許可する")
    expect(badge_calls.map(&:first).uniq).to eq ["clear"]

    toggle_switch
    expect_state "on", on: true
    expect_last_badge ["set", 3]
    expect(customer.music_push_subscriptions.reload.count).to eq 1
    expect(permission_requests).to eq 1
    expect(customer.passive_notifications.where(checked: false).count).to eq 3

    # 通知一覧も同じ設定。
    visit public_notifications_path
    expect_state "on", on: true
    toggle_switch
    expect_state "off", on: false
    visit public_customer_path(customer)
    expect_state "off", on: false
  end

  it "許可の拒否・登録の失敗ではONと表示せず、購読も残さない。明示的なOFFからの再ONに失敗してもOFFのまま" do
    launch_app_at public_notifications_path, answer: "denied"
    click_button "通知を許可する"
    expect_state "denied", on: false
    expect(page).to have_text("端末の設定からBeMyStyleの通知を許可してください")

    # 端末の設定で許可して戻ると、登録待ちになる。
    store(permission: "granted", failMethod: "POST")
    back_to_app
    expect_state "registration", on: true
    click_button "通知の受け取りを始める"
    expect_state "failed", on: false
    expect(browser_subscribed?).to be false
    expect(customer.music_push_subscriptions).to be_empty

    visit public_notifications_path
    expect_state "registration", on: true
    toggle_switch
    expect_state "off", on: false
    toggle_switch
    expect_state "failed", on: false
    visit public_notifications_path
    expect_state "off", on: false
  end

  it "解除に失敗したら、通知が届く状態のままなのでONに戻す" do
    launch_app_at public_customer_path(customer)
    click_button "通知を許可する"
    expect_state "on", on: true

    store(failMethod: "DELETE")
    toggle_switch
    expect_state "offFailed", on: true
    expect(customer.music_push_subscriptions.count).to eq 1
    expect_last_badge ["set", 2]
  end

  it "以前の画面でバッジをOFFにしていた会員はOFFを引き継いで購読を外し、別の会員の設定には影響しない" do
    launch_app_at public_customer_path(customer)
    click_button "通知を許可する"
    expect_state "on", on: true
    page.execute_script("localStorage.setItem('bemystyle:music-app-badge:' + arguments[0], 'off')", customer.id)
    visit public_customer_path(customer)
    expect_state "off", on: false
    expect(customer.music_push_subscriptions.reload).to be_empty

    page.driver.browser.manage.delete_all_cookies
    sign_in_as(other)
    visit public_customer_path(other)
    expect_state "registration", on: true
  end

  it "Web Push に対応しない環境ではOFFのまま操作できない" do
    launch_app_at public_notifications_path, noPush: "true"
    expect_state "unsupported", on: false
    expect(page).to have_css("#music-notifications-enabled:disabled", visible: :all)
    expect(page).to have_no_button("通知を許可する")
  end
end
