require "rails_helper"

# スレッドの @メンション候補が入力欄のすぐ上に出て、欄の中でスクロールでき、選んでもフォーカスが外れないことを実ブラウザ(ヘッドレス)で確認する。
# 指の操作は CDP で出す。ソフトウェアキーボードの開閉はヘッドレスでは再現できない(実機で確認する)。データはすべて架空。
RSpec.describe "Business スレッドのメンション候補の位置(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }

  before do
    members = 15.times.map { |i| create(:customer, name: format("参加者%02d", i), domain_name: "business") }
    [owner, me, *members].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, *members].each { |customer| ProjectMember.create!(project: project, customer: customer) }
    8.times { |i| ProjectChat.create!(project: project, project_thread: thread_record, customer: owner, content_format: :plain, body: "#{i}件目です。" * 10) }
  end

  after do
    page.driver.browser.manage.window.size = @original_window_size if @original_window_size
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false) if @touch_enabled
  rescue Selenium::WebDriver::Error::WebDriverError
    # ブラウザが既に終了しているときだけ。
  end

  def open_thread(viewport)
    visit new_business_customer_session_path
    fill_in "customer_email", with: me.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
    instance_exec(&viewport)
    # 前の例の下書きが残っていると本文に復元され、「@」が文の途中の文字になる。
    page.execute_script("window.localStorage.clear(); window.sessionStorage.clear();")
    visit business_project_thread_path(project, thread_record)
    expect(page).to have_css("[data-thread-dock] .business-composer__textarea")
  end

  def textarea
    find("[data-thread-dock] .business-composer__textarea")
  end

  def open_candidates(text = "@")
    textarea.click
    textarea.send_keys(text)
    expect(page).to have_css(".mention-autocomplete-item", minimum: 2, wait: 10)
    sleep 0.2
  end

  def layout
    page.evaluate_script(<<~JS)
      (function () {
        var list = document.querySelector(".mention-autocomplete:not([hidden])");
        var r = list.getBoundingClientRect();
        var c = document.querySelector("[data-thread-dock] .business-composer").getBoundingClientRect();
        return { gap: c.top - r.bottom, left: r.left - c.left, top: r.top, right: r.right, height: r.height, width: window.innerWidth,
                 scrollable: list.scrollHeight - list.clientHeight, scrollTop: list.scrollTop };
      })()
    JS
  end

  def expect_adjacent
    box = layout
    expect(box["gap"]).to be_between(0, 8)
    expect(box["left"]).to be_within(1).of(0)
    expect(box["top"]).to be >= 0
    expect(box["right"]).to be <= box["width"]
    box
  end

  def focused?
    page.evaluate_script("document.activeElement === document.querySelector('[data-thread-dock] .business-composer__textarea')")
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    it "#{label}: 候補は入力欄のすぐ上に出て、入力欄が伸びても付いてくる。多いときは候補欄の中でスクロールする" do
      open_thread(viewport)
      open_candidates
      box = expect_adjacent
      expect(box["height"]).to be <= 264
      expect(box["scrollable"]).to be > 0
      page.save_screenshot(Rails.root.join("tmp/screenshots/mention_position_#{label == 'PC' ? 'pc' : 'sp'}.png").to_s)

      # 候補を出したまま入力欄を伸ばす。
      page.execute_script("document.querySelector('[data-thread-dock] .business-composer__textarea').style.height = '140px'")
      sleep 0.2
      expect_adjacent

      find(".mention-autocomplete-item", text: "参加者03").click
      expect(textarea.value).to eq "@参加者03 "
      expect(focused?).to be true
      expect(page).to have_no_css(".mention-autocomplete-item")

      textarea.send_keys([:shift, :enter], "2行目", [:shift, :enter], "3行目 @")
      expect(page).to have_css(".mention-autocomplete-item", minimum: 2, wait: 10)
      sleep 0.2
      expect_adjacent
    end
  end

  it "スマホ: 画面を回転しても入力欄に付いてくる" do
    open_thread(-> { use_mobile_viewport })
    open_candidates
    apply_device_metrics(width: 844, height: 390, mobile: true)
    sleep 0.4
    expect_adjacent
    use_mobile_viewport
    sleep 0.4
    expect_adjacent
  end

  it "スマホ: 候補欄を指でスクロールしてもフォーカスは外れず、下の候補をタップで選べる" do
    # 指の操作は、ヘッドレスの実際のウィンドウ(既定は低い)の外では届かないため、画面全体が入る大きさにする。
    window = page.driver.browser.manage.window
    @original_window_size = window.size
    window.resize_to(800, 1100)
    open_thread(-> { use_mobile_viewport })
    browser = page.driver.browser
    browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
    @touch_enabled = true
    open_candidates
    x, y = page.evaluate_script("(function () { var r = document.querySelector('.mention-autocomplete:not([hidden])').getBoundingClientRect(); return [r.left + 60, r.bottom - 30]; })()")
    page_y = page.evaluate_script("window.scrollY")
    browser.execute_cdp("Input.synthesizeScrollGesture", x: x.round, y: y.round, yDistance: -160, gestureSourceType: "touch", speed: 800)
    sleep 0.4

    expect(focused?).to be true
    expect(expect_adjacent["scrollTop"]).to be > 50
    expect(page.evaluate_script("window.scrollY")).to eq page_y

    name, tap_x, tap_y = page.evaluate_script(<<~JS)
      (function () {
        var list = document.querySelector(".mention-autocomplete:not([hidden])").getBoundingClientRect();
        var row = Array.from(document.querySelectorAll(".mention-autocomplete-item")).filter(function (el) {
          var r = el.getBoundingClientRect(); return r.top >= list.top && r.bottom <= list.bottom;
        }).pop();
        var r = row.getBoundingClientRect();
        return [row.querySelector(".mention-autocomplete-username").textContent, r.left + 60, r.top + r.height / 2];
      })()
    JS
    browser.execute_cdp("Input.dispatchTouchEvent", type: "touchStart", touchPoints: [{ x: tap_x, y: tap_y }])
    browser.execute_cdp("Input.dispatchTouchEvent", type: "touchEnd", touchPoints: [])
    expect(page).to have_no_css(".mention-autocomplete-item")
    expect(textarea.value).to eq "#{name} "
    expect(focused?).to be true
  end
end
