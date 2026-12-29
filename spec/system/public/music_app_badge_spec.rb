require "rails_helper"

# 音楽側のホーム画面アイコンの未読バッジ(music/app_badge.js)を実ブラウザで確認する。
# Badging API はホーム画面に追加した Web アプリでしか表示されないため、navigator の関数を記録用に差し替えて呼び出しを見る。
RSpec.describe "音楽側のホーム画面アイコンの未読バッジ(画面側)", type: :system, js: true do
  let(:customer) { create(:customer, name: "バッジ確認ユーザー") }
  let(:other) { create(:customer, name: "相手") }

  def sign_in_via_form(target)
    visit new_customer_session_path
    fill_in "customer_email", with: target.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  def install_recorder(supported: true)
    page.execute_script(<<~JS, supported)
      window.__badgeCalls = [];
      window.__badgeErrors = [];
      window.addEventListener('error', function (e) { window.__badgeErrors.push(String(e.message)); });
      window.addEventListener('unhandledrejection', function (e) { window.__badgeErrors.push(String(e.reason)); });
      if (arguments[0]) {
        Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: function (n) { window.__badgeCalls.push(['set', n]); return Promise.reject(new Error('not installed')); } });
        Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: function () { window.__badgeCalls.push(['clear']); return Promise.resolve(); } });
      } else {
        Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: undefined });
        Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: undefined });
      }
    JS
  end

  def badge_calls
    page.evaluate_script("window.__badgeCalls")
  end

  def badge_errors
    page.evaluate_script("window.__badgeErrors")
  end

  def wait_until(timeout = 5)
    Timeout.timeout(timeout) { sleep 0.1 until yield }
  rescue Timeout::Error
    nil
  end

  def reload_handlers
    page.execute_script("document.dispatchEvent(new Event('turbolinks:load'))")
  end

  def back_to_app
    page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")
  end

  before do
    Domain.find_or_create_by!(name: "business")
    2.times { Notification.create!(visitor: other, visited: customer, action: "follow") }
    # NAKAMA だけの通知は音楽側の件数に入れない。
    Notification.create!(visitor: other, visited: customer, action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION)
    sign_in_via_form(customer)
  end

  it "ベルと同じ件数でバッジを付け、アプリに戻ったときに取り直し、既読・ログアウトで消す。別の会員でログインし直すとその会員の件数になる" do
    visit public_events_path
    install_recorder
    reload_handlers
    expect(badge_calls).to eq [["set", 2]]
    expect(page).to have_css(".count-circle", text: "2", visible: :all)

    # 新着(別の画面で受け取った通知)は、アプリに戻ったときに反映する。
    Notification.create!(visitor: other, visited: customer, action: "chat")
    back_to_app
    wait_until { badge_calls.last == ["set", 3] }
    expect(badge_calls.last).to eq ["set", 3]

    # 通知一覧を開くと既読になり、その画面でバッジが消える。
    visit public_notifications_path
    install_recorder
    reload_handlers
    expect(badge_calls).to eq [["clear"]]
    expect(Business::UnreadNotificationCount.call(customer)).to eq 1

    # ログアウト後の画面では消し、取り直しもしない。
    Notification.create!(visitor: other, visited: customer, action: "chat")
    page.execute_script("document.querySelector(arguments[0]).submit()", "form[action='#{destroy_customer_session_path}']")
    expect(page).to have_no_css(".count-circle", wait: 10)
    install_recorder
    reload_handlers
    back_to_app
    sleep 0.5
    expect(badge_calls).to eq [["clear"]]

    # 別の会員でログインし直すと、前の会員の件数は残らず、その会員の件数になる。
    Notification.create!(visitor: customer, visited: other, action: "follow")
    sign_in_via_form(other)
    visit public_events_path
    install_recorder
    reload_handlers
    expect(badge_calls).to eq [["set", 1]]
    expect(badge_errors).to eq []
  end

  it "取り直しの間にログインが切れていたら、バッジを消す" do
    visit public_events_path
    install_recorder
    page.driver.browser.manage.delete_all_cookies
    back_to_app
    wait_until { badge_calls.last == ["clear"] }
    expect(badge_calls).to eq [["clear"]]
  end

  it "Badging API に対応しない環境では何もせずエラーにならず、通知ベルは出る" do
    visit public_notifications_path
    Notification.create!(visitor: other, visited: customer, action: "chat")
    visit public_events_path
    install_recorder(supported: false)
    reload_handlers
    back_to_app
    expect(badge_errors).to eq []
    expect(page.find("body")["data-music-app-badge"]).to eq "1"
    expect(page).to have_css(".count-circle", text: "1", visible: :all)
  end
end
