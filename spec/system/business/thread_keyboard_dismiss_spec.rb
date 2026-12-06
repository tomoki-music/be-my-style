require "rails_helper"

# スレッドの入力中にメッセージ一覧を指でスクロールしたら、入力欄のフォーカスを外す(= スマホではキーボードが閉じる)ことを
# 実ブラウザ(ヘッドレス)で確認する。指の操作は CDP の Input.dispatchTouchEvent で出す。
# ソフトウェアキーボードそのもの・閉じたときの表示位置はヘッドレスでは再現できないため、ここではフォーカスの有無までを確認する(実機で確認する)。
# データはすべて架空。
RSpec.describe "Business スレッドのスクロールでキーボードを閉じる(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let!(:chats) do
    12.times.map do |i|
      ProjectChat.create!(project: project, project_thread: thread_record, customer: (i.even? ? member : owner), content_format: :plain,
                          body: "#{i + 1}件目の投稿です。" * 6)
    end
  end

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
  end

  after do
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false) if @touch_enabled
  rescue Selenium::WebDriver::Error::WebDriverError
    # ブラウザが既に終了しているときだけ。
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def start_on_phone
    sign_in_via_business_form(me)
    use_mobile_viewport
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
    @touch_enabled = true
    page.execute_script("window.localStorage.clear(); window.sessionStorage.clear();")
    visit business_project_thread_path(project, thread_record)
    expect(page).to have_css("[data-thread-dock] .business-composer__textarea")
  end

  def textarea
    find("[data-thread-dock] .business-composer__textarea")
  end

  def focused?
    page.evaluate_script("document.activeElement === document.querySelector('[data-thread-dock] .business-composer__textarea')")
  end

  def center_of(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var r = document.querySelector(#{selector.to_json}).getBoundingClientRect();
        return [Math.round(r.left + r.width / 2), Math.round(r.top + r.height / 2)];
      })()
    JS
  end

  # 見えている投稿の中心(上部バー・入力欄に隠れていない位置)。
  def visible_message_point
    page.evaluate_script(<<~JS)
      (function () {
        var dock = document.querySelector('[data-thread-dock]').getBoundingClientRect();
        var items = document.querySelectorAll('[data-thread-unread] .ba-bubble');
        for (var i = 0; i < items.length; i++) {
          var r = items[i].getBoundingClientRect();
          var y = Math.round(r.top + r.height / 2);
          if (y > 120 && y < dock.top - 40) return [Math.round(r.left + r.width / 2), y];
        }
        return null;
      })()
    JS
  end

  def touch(type, x = nil, y = nil)
    points = x ? [{ x: x, y: y }] : []
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: type, touchPoints: points)
  end

  # 指を置いて (dx, dy) だけ動かし、離す。
  def drag(from, dx: 0, dy: 0, steps: 4, release: true)
    x, y = from
    touch("touchStart", x, y)
    steps.times { |i| touch("touchMove", x + (dx * (i + 1) / steps), y + (dy * (i + 1) / steps)) }
    touch("touchEnd") if release
  end

  def focus_and_type(text)
    textarea.click
    textarea.send_keys(text)
    expect(focused?).to be true
  end

  it "入力中にメッセージ一覧を指で縦にスクロールし始めたら、フォーカスを外す。入力欄・本文・返信先・下書きは残り、再タップで続きを書ける" do
    start_on_phone
    within("#post-project_chat-#{chats[3].id}") { click_link "返信" }
    focus_and_type("書きかけの返信")
    # 下書きの自動保存を待つ。
    Timeout.timeout(5) do
      sleep 0.1 until page.evaluate_script("Object.keys(localStorage).some(function (k) { return k.indexOf('nakama-thread-draft:') === 0 && JSON.parse(localStorage.getItem(k)).body === '書きかけの返信'; })")
    end

    drag(visible_message_point, dy: 120)

    expect(focused?).to be false
    expect(page).to have_css("[data-thread-dock-panel]", visible: true)
    expect(page).to have_css(".ba-thread-dock__hide", visible: true)
    expect(textarea.value).to eq "書きかけの返信"
    expect(find("input[name='project_chat[reply_to_id]']", visible: :all).value).to eq chats[3].id.to_s
    expect(page).to have_css("[data-composer-reply]", visible: true, text: "オーナーさんへの返信")
    expect(page.evaluate_script("Object.keys(localStorage).filter(function (k) { return k.indexOf('nakama-thread-draft:') === 0; }).map(function (k) { return JSON.parse(localStorage.getItem(k)).body; })"))
      .to eq ["書きかけの返信"]

    textarea.click
    expect(focused?).to be true
    textarea.send_keys(:end, "の続き")
    expect(textarea.value).to eq "書きかけの返信の続き"
  end

  it "タップ程度の小さな動き・横方向の動き・自動スクロールでは閉じない" do
    start_on_phone
    focus_and_type("本文")
    point = visible_message_point

    # 指を置いて少しだけ動かす(タップのぶれ)。
    drag(point, dy: 6, steps: 2, release: false)
    expect(focused?).to be true
    touch("touchCancel")

    drag(point, dx: 80, dy: 10)
    expect(focused?).to be true

    # 未読・返信元への移動、画像の読み込みによる位置合わせはプログラムからのスクロール。
    page.execute_script("window.scrollTo(0, 0)")
    page.execute_script("document.getElementById('post-project_chat-#{chats.last.id}').scrollIntoView({ block: 'center' })")
    page.execute_script("window.scrollBy(0, -200)")
    expect(focused?).to be true
  end

  it "入力欄の中の長文スクロール・入力欄のボタンの上で始めた操作・メンション候補の上の操作では閉じない" do
    start_on_phone
    focus_and_type((1..30).map { |i| "#{i}行目" }.join("\n"))
    expect(page.evaluate_script("(function (t) { return t.scrollHeight > t.clientHeight; })(document.querySelector('[data-thread-dock] .business-composer__textarea'))")).to be true

    drag(center_of("[data-thread-dock] .business-composer__textarea"), dy: 80)
    expect(focused?).to be true

    drag(center_of("[data-thread-dock] .business-composer__attach-btn"), dy: -60)
    expect(focused?).to be true

    textarea.send_keys(:end, "\n@")
    expect(page).to have_css(".mention-autocomplete", visible: true, wait: 5)
    drag(center_of(".mention-autocomplete"), dy: 40)
    expect(focused?).to be true
  end

  it "日本語の変換中は閉じず、変換を確定した後のスクロールでは閉じる" do
    start_on_phone
    focus_and_type("にほんご")
    page.execute_script("document.querySelector('[data-thread-dock] .business-composer__textarea').dispatchEvent(new CompositionEvent('compositionstart', { data: '' }))")

    drag(visible_message_point, dy: 120)
    expect(focused?).to be true
    expect(textarea.value).to eq "にほんご"

    page.execute_script("document.querySelector('[data-thread-dock] .business-composer__textarea').dispatchEvent(new CompositionEvent('compositionend', { data: 'にほんご' }))")
    drag(visible_message_point, dy: -120)
    expect(focused?).to be false
    expect(textarea.value).to eq "にほんご"
  end

  it "PC: マウスホイールやスクロールではフォーカスを外さない" do
    sign_in_via_business_form(me)
    use_desktop_viewport
    page.execute_script("window.localStorage.clear(); window.sessionStorage.clear();")
    visit business_project_thread_path(project, thread_record)
    focus_and_type("PCで入力中")

    page.driver.browser.action.scroll_by(0, -400).perform
    page.execute_script("window.scrollBy(0, 300)")
    expect(focused?).to be true
    expect(textarea.value).to eq "PCで入力中"
  end
end
