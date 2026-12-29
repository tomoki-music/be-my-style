require "rails_helper"

# 音楽側の「この端末へのプッシュ通知」(business/push_subscription.js を共用)を実ブラウザで確認する。
# Service Worker(/public/sw.js)は本物を登録し、Push サービスへの購読と通知の許可だけを差し替える。
RSpec.describe "BeMyStyle の Web Push の購読(画面側)", type: :system, js: true do
  let(:customer) { create(:customer, name: "プッシュ確認ユーザー") }
  let(:keys) { browser_push_keys }

  before do
    stub_business_web_push_env
    visit new_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    find("input[type='submit'], button[type='submit']", match: :first).click
    expect(page).to have_no_current_path(new_customer_session_path, wait: 10)
    visit public_notifications_path
  end

  def stub_browser_push
    page.execute_script(<<~JS, BusinessWebPushHelpers::APPLE_ENDPOINT, keys[:p256dh], keys[:auth])
      var endpoint = arguments[0], p256dh = arguments[1], auth = arguments[2];
      var notification = { permission: 'default', requestPermission: function () {
        notification.permission = 'granted';
        return Promise.resolve('granted');
      } };
      Object.defineProperty(window, 'Notification', { configurable: true, value: notification });
      var current = null;
      PushManager.prototype.getSubscription = function () { return Promise.resolve(current); };
      PushManager.prototype.subscribe = function () {
        current = {
          endpoint: endpoint,
          toJSON: function () { return { endpoint: endpoint, keys: { p256dh: p256dh, auth: auth } }; },
          unsubscribe: function () { current = null; return Promise.resolve(true); }
        };
        return Promise.resolve(current);
      };
    JS
  end

  it "/public/ の範囲で購読し、アイコンの件数の ON/OFF をサーバーにも保存し、解除できる" do
    stub_browser_push

    within("[data-music-push]") do
      expect(page).to have_text("現在：オフ", wait: 10)
      click_button "この端末で通知を受け取る"
      expect(page).to have_text("現在：オン。アプリを閉じていても新着通知が届きます。")
    end
    subscription = customer.music_push_subscriptions.first!
    expect(subscription.badge_enabled).to eq true
    expect(customer.business_push_subscriptions).to be_empty

    scope = page.evaluate_async_script(<<~JS)
      var done = arguments[0];
      navigator.serviceWorker.getRegistration('/public/').then(function (r) { done(r ? r.scope : null); });
    JS
    expect(scope).to end_with("/public/")

    find("label[for='music-app-badge-enabled']").click
    expect(page).to have_css("[data-music-app-badge-toggle]:not(:checked):not(:disabled)", visible: :all)
    expect(subscription.reload.badge_enabled).to eq false

    within("[data-music-push]") do
      click_button "この端末で受け取らない"
      expect(page).to have_text("現在：オフ")
    end
    expect(customer.music_push_subscriptions.reload).to be_empty
  end
end
