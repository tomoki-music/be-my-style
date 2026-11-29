require "rails_helper"

# ホーム画面アイコンの未読バッジ(business/app_badge.js)を実ブラウザで確認する。
# Badging API はホーム画面に追加した Web アプリでしか表示されないため、navigator の関数を記録用に差し替えて呼び出しを見る。
RSpec.describe "NAKAMA のホーム画面アイコンの未読バッジ(画面側)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:customer) { create(:customer, name: "バッジ確認ユーザー", domain_name: "business", onboarding_done: true) }
  let(:other) { create(:customer, name: "相手", domain_name: "business") }

  def sign_in_via_business_form
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def install_recorder
    page.execute_script(<<~JS)
      window.__badgeCalls = [];
      window.__badgeErrors = [];
      window.addEventListener('error', function (e) { window.__badgeErrors.push(String(e.message)); });
      window.addEventListener('unhandledrejection', function (e) { window.__badgeErrors.push(String(e.reason)); });
      Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: function (n) { window.__badgeCalls.push(['set', n]); return Promise.reject(new Error('not installed')); } });
      Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: function () { window.__badgeCalls.push(['clear']); return Promise.resolve(); } });
    JS
  end

  def badge_calls
    page.evaluate_script("window.__badgeCalls")
  end

  def wait_until(timeout = 5)
    Timeout.timeout(timeout) { sleep 0.1 until yield }
  rescue Timeout::Error
    nil
  end

  def badge_errors
    page.evaluate_script("window.__badgeErrors")
  end

  before do
    2.times { Notification.create!(visitor: other, visited: customer, action: "follow") }
    sign_in_via_business_form
  end

  it "画面の件数でバッジを付け、アプリに戻ったときは最新の件数を取り直し、0 件で消す(拒否されてもエラーにしない)" do
    install_recorder
    page.execute_script("document.dispatchEvent(new Event('turbolinks:load'))")
    expect(badge_calls).to eq [["set", 2]]

    Notification.create!(visitor: other, visited: customer, action: "follow")
    page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")
    wait_until { badge_calls.last == ["set", 3] }
    expect(badge_calls.last).to eq ["set", 3]

    customer.passive_notifications.update_all(checked: true)
    page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")
    wait_until { badge_calls.last == ["clear"] }
    expect(badge_calls.last).to eq ["clear"]
    expect(badge_errors).to eq []
  end

  it "Web Push が使えないとき(鍵が未設定)は、通知設定から通知の許可だけを求め、許可されると開いている間のバッジを付ける" do
    visit business_notification_setting_path
    install_recorder
    page.execute_script(<<~JS)
      var fake = { permission: 'default', requestPermission: function () { fake.permission = 'granted'; return Promise.resolve('granted'); } };
      Object.defineProperty(window, 'Notification', { configurable: true, value: fake });
      document.querySelector('[data-app-badge-permission]').removeAttribute('data-push-ready');
      document.dispatchEvent(new Event('turbolinks:load'));
    JS

    within("[data-app-badge-permission]") do
      expect(page).to have_text("現在：表示しない（通知の許可が必要です）")
      click_button "未読数の表示を許可する"
      expect(page).to have_text("現在：アプリを開いている間、アイコンに未読の数を表示します（通知は許可されています）")
      expect(page).to have_no_button("未読数の表示を許可する")
      expect(page).to have_no_button("この端末で通知を受け取る")
    end
    wait_until { badge_calls.last == ["set", 2] }
    expect(badge_calls.last).to eq ["set", 2]
    expect(badge_errors).to eq []
  end

  it "Badging API に対応しない環境では何もせず、エラーにならない" do
    page.execute_script(<<~JS)
      window.__badgeErrors = [];
      window.addEventListener('error', function (e) { window.__badgeErrors.push(String(e.message)); });
      Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: undefined });
      Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: undefined });
      document.dispatchEvent(new Event('turbolinks:load'));
      document.dispatchEvent(new Event('visibilitychange'));
    JS
    expect(badge_errors).to eq []
    expect(page.find("body")["data-nakama-app-badge"]).to eq "2"
    expect(page).to have_css(".ba-nav-badge", text: "2", visible: :all)
  end
end
