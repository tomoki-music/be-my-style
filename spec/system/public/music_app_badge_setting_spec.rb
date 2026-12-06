require "rails_helper"

# 「ホーム画面アイコンに未読件数を表示」の設定(マイページ・通知一覧、music/app_badge.js)を実ブラウザで確認する。
# 画面のスクリプトより先に、ホーム画面のアプリとして開いた状態(display-mode: standalone)・Badging API の記録用の関数・
# 通知の許可(iPhone 側)の代わりを差し込む。記録と許可の状態はページを読み直しても残るよう sessionStorage に置く。
# 設定そのものは本物と同じ localStorage に保存される。実機のアイコン表示はこの spec では確認できない。
RSpec.describe "音楽側のホーム画面アイコンの未読件数の設定", type: :system, js: true do
  let(:customer) { create(:customer, name: "設定する人") }
  let(:other) { create(:customer, name: "別の会員") }
  let(:sender) { create(:customer, name: "送った人") }

  APP_STUB = <<~JS.freeze
    (function () {
      var log = function (entry) {
        var calls = JSON.parse(sessionStorage.getItem('__badgeCalls') || '[]');
        calls.push(entry);
        sessionStorage.setItem('__badgeCalls', JSON.stringify(calls));
      };
      var originalMatchMedia = window.matchMedia.bind(window);
      window.matchMedia = function (query) {
        if (query === '(display-mode: standalone)') return { matches: true, media: query, addListener: function () {}, removeListener: function () {} };
        return originalMatchMedia(query);
      };
      if (sessionStorage.getItem('__unsupported') === 'true') {
        Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: undefined });
        Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: undefined });
      } else {
        Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: function (n) { log(['set', n]); return Promise.resolve(); } });
        Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: function () { log(['clear']); return Promise.resolve(); } });
      }
      var fake = {
        requestPermission: function (callback) {
          sessionStorage.setItem('__permissionRequests', String(Number(sessionStorage.getItem('__permissionRequests') || 0) + 1));
          sessionStorage.setItem('__permission', 'granted');
          if (callback) callback('granted');
          return Promise.resolve('granted');
        }
      };
      Object.defineProperty(fake, 'permission', { get: function () { return sessionStorage.getItem('__permission') || 'granted'; } });
      Object.defineProperty(window, 'Notification', { configurable: true, value: fake });
    })();
  JS

  SWITCH_LABEL = "ホーム画面アイコンに未読件数を表示".freeze

  before do
    Domain.find_or_create_by!(name: "business")
    2.times { Notification.create!(visitor: sender, visited: customer, action: "chat") }
    Notification.create!(visitor: sender, visited: other, action: "chat")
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

  def sign_out
    page.execute_script(<<~JS)
      var link = document.createElement('a');
      link.href = '/customers/sign_out';
      link.setAttribute('data-method', 'delete');
      document.body.appendChild(link);
      link.click();
    JS
    expect(page).to have_no_css("body[data-music-app-badge-url]", wait: 10)
  end

  # ホーム画面のアイコンから path を開いたアプリにする。permission は iPhone 側の通知許可。
  def launch_app_at(path, permission: "granted", unsupported: false)
    visit path
    @stub_id ||= page.driver.browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: APP_STUB)["identifier"]
    page.execute_script("sessionStorage.clear(); sessionStorage.setItem('__permission', arguments[0]); if (arguments[1]) sessionStorage.setItem('__unsupported', 'true');", permission, unsupported)
    visit path
  end

  # アプリを閉じて開き直す(ウィンドウごとの記録は消え、端末の設定=localStorage は残る)。
  def restart_app_at(path)
    page.execute_script("sessionStorage.clear()")
    visit path
  end

  def badge_calls
    page.evaluate_script("JSON.parse(sessionStorage.getItem('__badgeCalls') || '[]')")
  end

  def reset_calls
    page.execute_script("sessionStorage.removeItem('__badgeCalls')")
  end

  def permission_requests
    page.evaluate_script("Number(sessionStorage.getItem('__permissionRequests') || 0)")
  end

  def back_to_app
    page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")
  end

  def wait_until(timeout = 5)
    Timeout.timeout(timeout) { sleep 0.1 until yield }
  rescue Timeout::Error
    nil
  end

  def setting
    find("[data-music-app-badge-permission]")
  end

  def switch_on?
    find("#music-app-badge-enabled", visible: :all).checked?
  end

  def toggle_switch
    find("label", text: SWITCH_LABEL).click
  end

  def unread_count(target)
    target.passive_notifications.for_music.where(checked: false).count
  end

  it "初期値は ON。OFF にするとすぐ消え、画面復帰・画面移動・再起動でも出さない。再 ON で今の未読数をすぐ反映し、操作で既読にしない" do
    sign_in_as(customer)
    launch_app_at(public_customer_path(customer))

    # 初期値は ON で、許可済みなので現在の未読数を付ける。
    expect(setting["data-state"]).to eq "granted"
    expect(switch_on?).to be true
    expect(page).to have_no_button("iPhoneで表示を許可する")
    wait_until { badge_calls.include?(["set", 2]) }
    expect(badge_calls).to include(["set", 2])

    # OFF にした直後に消す。
    reset_calls
    toggle_switch
    expect(setting).to have_text("現在：オフ（アイコンに未読件数を表示しません）。")
    expect(setting["data-state"]).to eq "off"
    expect(switch_on?).to be false
    expect(badge_calls).to eq [["clear"]]

    # 新着が来ても、画面復帰(定期更新と同じ取り直し)・画面移動では付けない。
    Notification.create!(visitor: sender, visited: customer, action: "chat")
    back_to_app
    visit public_events_path
    expect(page).to have_css(".count-circle", text: "3", visible: :all)
    back_to_app
    sleep 0.5
    expect(badge_calls.map(&:first).uniq).to eq ["clear"]

    # 再起動しても OFF のまま。
    restart_app_at(public_customer_path(customer))
    expect(setting["data-state"]).to eq "off"
    expect(switch_on?).to be false
    sleep 0.5
    expect(badge_calls).not_to be_empty
    expect(badge_calls.map(&:first).uniq).to eq ["clear"]

    # ON に戻すと、許可済みなのでサーバーの今の未読数をすぐ付ける(画面を開いた後の新着も含む)。
    Notification.create!(visitor: sender, visited: customer, action: "chat")
    reset_calls
    toggle_switch
    expect(setting["data-state"]).to eq "granted"
    expect(switch_on?).to be true
    wait_until { badge_calls.last == ["set", 4] }
    expect(badge_calls.last).to eq ["set", 4]
    expect(permission_requests).to eq 0

    # 設定の操作では通知を既読にしない。
    expect(unread_count(customer)).to eq 4
  end

  it "設定は会員ごと。別の会員に切り替えるとその会員の設定(初期値 ON)になり、戻すと元の会員の設定に戻る" do
    sign_in_as(customer)
    launch_app_at(public_customer_path(customer))
    toggle_switch
    expect(setting["data-state"]).to eq "off"

    sign_out
    sign_in_as(other)
    reset_calls
    visit public_customer_path(other)
    expect(setting["data-state"]).to eq "granted"
    expect(switch_on?).to be true
    wait_until { badge_calls.include?(["set", 1]) }
    expect(badge_calls).to include(["set", 1])

    sign_out
    sign_in_as(customer)
    reset_calls
    visit public_customer_path(customer)
    expect(setting["data-state"]).to eq "off"
    expect(switch_on?).to be false
    sleep 0.5
    expect(badge_calls.map(&:first).uniq).to eq ["clear"]
  end

  it "ON でも iPhone の許可待ちなら状態とボタンを出し、押したときだけ許可を求める。許可済みには出さず、通知一覧でも同じ設定を使う" do
    sign_in_as(customer)
    launch_app_at(public_customer_path(customer), permission: "default")

    expect(setting["data-state"]).to eq "standby"
    expect(setting).to have_text("現在：オン（iPhone の許可待ち）。")
    expect(switch_on?).to be true
    expect(permission_requests).to eq 0

    # OFF の間は許可ボタンを出さない。
    toggle_switch
    expect(page).to have_no_button("iPhoneで表示を許可する")
    toggle_switch
    expect(page).to have_button("iPhoneで表示を許可する")
    expect(permission_requests).to eq 0

    reset_calls
    click_button "iPhoneで表示を許可する"
    expect(setting).to have_text("現在：オン（アプリを開いている間、アイコンに未読件数を表示します）。")
    expect(page).to have_no_button("iPhoneで表示を許可する")
    expect(permission_requests).to eq 1
    wait_until { badge_calls.last == ["set", 2] }
    expect(badge_calls.last).to eq ["set", 2]

    # 許可済みなので、再起動後も求めない。
    restart_app_at(public_customer_path(customer))
    page.execute_script("sessionStorage.setItem('__permission', 'granted')")
    visit public_customer_path(customer)
    expect(setting["data-state"]).to eq "granted"
    expect(page).to have_no_button("iPhoneで表示を許可する")

    # 通知一覧のスイッチも同じ設定。そこで OFF にするとマイページでも OFF。
    visit public_notifications_path
    expect(setting["data-state"]).to eq "granted"
    toggle_switch
    expect(setting["data-state"]).to eq "off"
    visit public_customer_path(customer)
    expect(setting["data-state"]).to eq "off"
    # 回数の記録は再起動で数え直している。再起動後は一度も求めていない。
    expect(permission_requests).to eq 0
  end

  it "iPhone の通知が拒否されている・非対応の端末では、その状態を表示して許可ボタンを出さない" do
    sign_in_as(customer)
    launch_app_at(public_customer_path(customer), permission: "denied")
    expect(setting["data-state"]).to eq "denied"
    expect(setting).to have_text("iPhone の通知が許可されていないため表示されません")
    expect(page).to have_no_button("iPhoneで表示を許可する")

    launch_app_at(public_customer_path(customer), unsupported: true)
    expect(setting["data-state"]).to eq "unsupported"
    expect(setting).to have_text("この端末・ブラウザではアイコンに未読件数を表示できません")
    expect(page).to have_no_button("iPhoneで表示を許可する")
    expect(page).to have_css(".count-circle", text: "2", visible: :all)
  end
end
