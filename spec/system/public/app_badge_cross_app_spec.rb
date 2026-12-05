require "rails_helper"

# 音楽側(BeMyStyle)と NAKAMA は同じ application.js・同じウィンドウ(Turbolinks)で行き来できるため、
# ホーム画面のアプリとして開いたウィンドウでは、起動元と同じアプリだけがアイコンのバッジを付け・消しするかを確認する
# (app_launch_origin.js, music/app_badge.js, business/app_badge.js)。
# 画面のスクリプトより先に「ホーム画面のアプリとして開いた状態」(display-mode: standalone)と、Badging API の記録用の関数を差し込む。
# 記録はページを読み直しても残るよう sessionStorage に置く。実機のアイコン表示はこの spec では確認できない。
RSpec.describe "音楽側と NAKAMA のアイコンのバッジが混ざらないか", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:customer) { create(:customer, name: "両方使う人", onboarding_done: true) }
  let(:other) { create(:customer, name: "相手") }

  STANDALONE_STUB = <<~JS.freeze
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
      Object.defineProperty(navigator, 'setAppBadge', { configurable: true, value: function (n) { log(['set', n]); return Promise.resolve(); } });
      Object.defineProperty(navigator, 'clearAppBadge', { configurable: true, value: function () { log(['clear']); return Promise.resolve(); } });
    })();
  JS

  def add_unread(target, music:, nakama:)
    # follow は両方のベルに数えるため使わない。
    music.times { Notification.create!(visitor: other, visited: target, action: "chat") }
    nakama.times { Notification.create!(visitor: other, visited: target, action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION) }
  end

  before do
    customer.domains << business_domain unless customer.business_user?
    add_unread(customer, music: 2, nakama: 7)
  end

  after do
    page.driver.browser.execute_cdp("Page.removeScriptToEvaluateOnNewDocument", identifier: @stub_id) if @stub_id
  end

  # そのウィンドウを、ホーム画面のアイコンから launch_path を開いたアプリにする(それまでの起動元の記録は消す)。
  def launch_app_at(launch_path)
    visit launch_path
    @stub_id ||= page.driver.browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: STANDALONE_STUB)["identifier"]
    page.execute_script("sessionStorage.clear()")
    visit launch_path
  end

  def launched_app
    page.evaluate_script("sessionStorage.getItem('bemystyle:launched-app')")
  end

  def sign_in_with(button, as: customer)
    fill_in "customer_email", with: as.email
    fill_in "customer_password", with: "password"
    click_button button
  end

  def sign_out
    page.execute_script(<<~JS)
      var link = document.createElement('a');
      link.href = '/customers/sign_out';
      link.setAttribute('data-method', 'delete');
      document.body.appendChild(link);
      link.click();
    JS
    expect(page).to have_no_css("body[data-music-app-badge-url], body[data-nakama-app-badge-url]", wait: 10)
  end

  def badge_calls
    page.evaluate_script("JSON.parse(sessionStorage.getItem('__badgeCalls') || '[]')")
  end

  def reset_calls
    page.execute_script("sessionStorage.removeItem('__badgeCalls')")
  end

  def settle
    sleep 0.5
    badge_calls
  end

  def visit_and_settle(path)
    reset_calls
    visit path
    settle
  end

  def reload_and_settle
    reset_calls
    page.driver.browser.navigate.refresh
    settle
  end

  def back_and_settle
    reset_calls
    page.go_back
    settle
  end

  context "BeMyStyle(音楽側)のアイコンから開いたウィンドウ" do
    before do
      launch_app_at(new_customer_session_path)
      expect(launched_app).to eq "music"
      sign_in_with("ログイン")
      expect(page).to have_content("ログインしました", wait: 10)
    end

    it "/business へ移っても NAKAMA の 7 を付けず、音楽側に戻ると 2 のまま(再読み込み・戻るでも同じ)" do
      expect(visit_and_settle(public_events_path)).to eq [["set", 2]]

      expect(visit_and_settle(business_root_path)).to eq []
      expect(page.find("body")["data-nakama-app-badge"]).to eq "7"
      expect(reload_and_settle).to eq []

      expect(visit_and_settle(public_events_path)).to eq [["set", 2]]
      expect(back_and_settle).to eq []
      expect(page).to have_current_path(business_root_path)
      expect(visit_and_settle(public_events_path)).to eq [["set", 2]]
      expect(reload_and_settle).to eq [["set", 2]]
      expect(launched_app).to eq "music"
    end

    it "NAKAMA が 0 件でも、/business へ移ったときに音楽側の 2 を消さない" do
      customer.passive_notifications.where(action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION).update_all(checked: true)

      expect(visit_and_settle(public_events_path)).to eq [["set", 2]]
      expect(visit_and_settle(business_root_path)).to eq []
      expect(page.find("body")["data-nakama-app-badge"]).to eq "0"
      expect(visit_and_settle(public_events_path)).to eq [["set", 2]]
    end

    it "ログアウトして別のアカウントでログインしても起動元は音楽側のまま、その人の件数で合わせる" do
      second = create(:customer, name: "別の人", onboarding_done: true)
      second.domains << business_domain unless second.business_user?
      add_unread(second, music: 3, nakama: 5)

      sign_out
      visit new_customer_session_path
      sign_in_with("ログイン", as: second)
      expect(page).to have_content("ログインしました", wait: 10)

      expect(launched_app).to eq "music"
      expect(visit_and_settle(public_events_path)).to eq [["set", 3]]
      expect(visit_and_settle(business_root_path)).to eq []
    end
  end

  context "BeMyStyle(音楽側)のアイコンからトップ(/)を開いたウィンドウ" do
    # 通知一覧を開くと音楽側の通知が既読になる(音楽側の未読は 0 件になる)。
    def read_all_and_settle
      visit_and_settle(public_notifications_path)
    end

    it "ログイン済みなら、音楽側の 2 を付け、全件既読で消す" do
      visit new_customer_session_path
      sign_in_with("ログイン")
      expect(page).to have_content("ログインしました", wait: 10)

      launch_app_at(root_path)
      expect(page).to have_current_path(root_path)
      expect(launched_app).to eq "music"
      expect(settle).to eq [["set", 2]]

      expect(read_all_and_settle).to eq [["clear"]]
      expect(visit_and_settle(root_path)).to eq [["clear"]]
    end

    it "未ログインで開いてからログインしても起動元は音楽側で、2 を付け、全件既読で消す" do
      launch_app_at(root_path)
      expect(page).to have_current_path(root_path)
      expect(launched_app).to eq "music"

      visit new_customer_session_path
      reset_calls
      sign_in_with("ログイン")
      expect(page).to have_content("ログインしました", wait: 10)
      expect(launched_app).to eq "music"
      expect(settle).to eq [["set", 2]]

      expect(read_all_and_settle).to eq [["clear"]]
    end
  end

  context "NAKAMA のアイコンから開いたウィンドウ" do
    before do
      launch_app_at(new_business_customer_session_path)
      expect(launched_app).to eq "nakama"
      sign_in_with("ログインする")
      expect(page).to have_current_path(business_root_path, wait: 10)
    end

    it "音楽側の利用規約へ移っても音楽側の件数で上書きせず、戻ると 7 に合わせる(再読み込みでも同じ)" do
      expect(visit_and_settle(business_root_path)).to eq [["set", 7]]

      expect(visit_and_settle(public_terms_path)).to eq []
      expect(page.find("body")["data-music-app-badge"]).to eq "2"
      expect(reload_and_settle).to eq []

      expect(back_and_settle).to eq [["set", 7]]
      expect(page).to have_current_path(business_root_path)
      expect(reload_and_settle).to eq [["set", 7]]
    end

    it "NAKAMA だけで使っているときは、件数の増減と 0 件の消去がこれまでどおり動く" do
      expect(visit_and_settle(business_root_path)).to eq [["set", 7]]

      add_unread(customer, music: 0, nakama: 1)
      expect(visit_and_settle(business_root_path)).to eq [["set", 8]]

      customer.passive_notifications.update_all(checked: true)
      expect(visit_and_settle(business_root_path)).to eq [["clear"]]
    end

    it "ログアウトして別のアカウントでログインしても起動元は NAKAMA のまま" do
      second = create(:customer, name: "別の人", onboarding_done: true)
      second.domains << business_domain unless second.business_user?
      add_unread(second, music: 3, nakama: 5)

      sign_out
      visit new_business_customer_session_path
      sign_in_with("ログインする", as: second)
      expect(page).to have_current_path(business_root_path, wait: 10)

      expect(launched_app).to eq "nakama"
      expect(settle).to include(["set", 5])
      expect(visit_and_settle(public_terms_path)).to eq []
    end
  end

  context "最初の画面が転送の後だったウィンドウ(転送前の画面が分からない)" do
    let(:business_only) { create(:customer, name: "NAKAMAだけの人", domain_name: "business", onboarding_done: true) }

    before do
      add_unread(business_only, music: 0, nakama: 4)
      # ブラウザでログインしておき、ホーム画面の BeMyStyle アイコン(/)から開くと /business へ転送される状態にする。
      visit new_business_customer_session_path
      sign_in_with("ログインする", as: business_only)
      expect(page).to have_current_path(business_root_path, wait: 10)
    end

    it "音楽側から開いて /business へ転送されたら NAKAMA と決めず、どちらのバッジも付け・消ししない" do
      launch_app_at(root_path)
      expect(page).to have_current_path(business_root_path, wait: 10)
      expect(launched_app).to eq "unknown"
      expect(settle).to eq []

      expect(visit_and_settle(business_root_path)).to eq []
      expect(reload_and_settle).to eq []
      expect(visit_and_settle(public_terms_path)).to eq []
      expect(launched_app).to eq "unknown"
    end
  end
end
