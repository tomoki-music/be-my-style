require "rails_helper"

# 通知設定の「この端末への通知」(business/push_subscription.js)を実ブラウザで確認する。
# Service Worker(/business/sw.js)は本物を登録し、Push サービスへの購読(PushManager)と通知の許可だけを差し替える
# (ボタンを押した時点で呼ばれるため、画面を開いた後に差し替えれば効く)。
RSpec.describe "NAKAMA の Web Push の購読(画面側)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:customer) { create(:customer, name: "プッシュ確認ユーザー", domain_name: "business", onboarding_done: true) }
  let(:keys) { browser_push_keys }

  before do
    stub_business_web_push_env
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
    visit business_notification_setting_path
  end

  def stub_browser_push(permission: "default", grant: true)
    page.execute_script(<<~JS, BusinessWebPushHelpers::APPLE_ENDPOINT, keys[:p256dh], keys[:auth], permission, grant)
      var endpoint = arguments[0], p256dh = arguments[1], auth = arguments[2], grant = arguments[4];
      window.__pushCalls = [];
      window.__pushErrors = [];
      window.addEventListener('error', function (e) { window.__pushErrors.push(String(e.message)); });
      var notification = { permission: arguments[3], requestPermission: function () {
        notification.permission = grant ? 'granted' : 'denied';
        return Promise.resolve(notification.permission);
      } };
      Object.defineProperty(window, 'Notification', { configurable: true, value: notification });
      var current = null;
      PushManager.prototype.getSubscription = function () { return Promise.resolve(current); };
      PushManager.prototype.subscribe = function (options) {
        window.__pushCalls.push({ userVisibleOnly: options.userVisibleOnly, keyLength: options.applicationServerKey.length });
        current = {
          endpoint: endpoint,
          toJSON: function () { return { endpoint: endpoint, keys: { p256dh: p256dh, auth: auth } }; },
          unsubscribe: function () { current = null; return Promise.resolve(true); }
        };
        return Promise.resolve(current);
      };
    JS
  end

  def wait_until(timeout = 5)
    Timeout.timeout(timeout) { sleep 0.1 until yield }
  rescue Timeout::Error
    nil
  end

  it "ボタンで通知を許可して購読し、この端末を登録する。「受け取らない」で解除する" do
    stub_browser_push

    within("[data-app-badge-permission]") do
      expect(page).to have_text("現在：オフ", wait: 10)
      click_button "この端末で通知を受け取る"
      expect(page).to have_text("現在：オン（この端末に通知が届き、アイコンに未読の数が付きます）")
    end
    expect(page.evaluate_script("window.__pushCalls")).to eq [{ "userVisibleOnly" => true, "keyLength" => 65 }]
    expect(customer.business_push_subscriptions.pluck(:endpoint)).to eq [BusinessWebPushHelpers::APPLE_ENDPOINT]

    # Service Worker は /business の範囲で登録されている
    scope = page.evaluate_async_script(<<~JS)
      var done = arguments[0];
      navigator.serviceWorker.getRegistration('/business').then(function (r) { done(r ? r.scope : null); });
    JS
    expect(scope).to end_with("/business")

    within("[data-app-badge-permission]") do
      click_button "この端末で受け取らない"
      expect(page).to have_text("現在：オフ")
      expect(page).to have_button("この端末で通知を受け取る")
    end
    wait_until { customer.business_push_subscriptions.reload.empty? }
    expect(customer.business_push_subscriptions.reload).to be_empty
    expect(page.evaluate_script("window.__pushErrors")).to eq []
  end

  it "通知を許可しなかったときは、端末の設定から許可する方法を案内し、登録しない" do
    stub_browser_push(grant: false)

    within("[data-app-badge-permission]") do
      expect(page).to have_text("現在：オフ", wait: 10)
      click_button "この端末で通知を受け取る"
      expect(page).to have_text("通知が許可されていません")
      expect(page).to have_text("設定 → 通知 → NAKAMA")
    end
    expect(customer.business_push_subscriptions).to be_empty
  end
end
