require "rails_helper"

# スレッドの画面下部に固定した入力欄を、スマホ幅と PC 幅の実ブラウザ(ヘッドレス)で確認する。
# ソフトウェアキーボードそのものはヘッドレスでは出せないため、ここでは確認しない(実機で確認する)。
# データはすべて架空。
RSpec.describe "Business スレッドの固定入力欄(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
    12.times do |i|
      ProjectChat.create!(project: project, project_thread: thread_record, customer: (i.even? ? member : owner), content_format: :plain,
                          body: "#{i + 1}件目の投稿です。" * 6)
    end
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def rect(selector)
    page.evaluate_script("(function () { var r = document.querySelector(#{selector.to_json}).getBoundingClientRect(); " \
                         "return { top: r.top, bottom: r.bottom, left: r.left, right: r.right, height: r.height }; })()").transform_keys(&:to_sym)
  end

  def scroll_to_bottom
    page.execute_script("window.scrollTo(0, document.documentElement.scrollHeight)")
  end

  def scroll_y
    page.evaluate_script("window.scrollY")
  end

  # 要素の中心を押したとき、その要素(の子孫)が押されるか(固定の入力欄・下部ナビに隠れていないか)。
  def tappable?(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var el = document.querySelector(#{selector.to_json});
        var r = el.getBoundingClientRect();
        var hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
        return !!hit && (hit === el || el.contains(hit));
      })()
    JS
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  def shot(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    key = label == "スマホ" ? "sp" : "pc"

    it "#{label}: 入力欄は読み進めても画面下部に表示され、下部ナビ・左ナビと重ならず、最後の投稿と「スレッド一覧へ」を隠さない" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      expect(page).to have_css("[data-thread-dock] .business-composer__textarea")
      viewport_height = page.evaluate_script("window.innerHeight")
      page.execute_script("window.scrollTo(0, 300)")
      dock = rect(".ba-thread-dock__panel")
      expect(dock[:bottom]).to be_within(2).of(label == "スマホ" ? rect(".ba-bottomnav")[:top] : viewport_height)
      expect(dock[:height]).to be < viewport_height * 0.5

      if label == "スマホ"
        expect(page.evaluate_script("getComputedStyle(document.querySelector('.ba-bottomnav')).display")).not_to eq "none"
      else
        # 左ナビの右から始まり、本文の投稿カードと同じ幅にそろう。
        expect(dock[:left]).to be >= rect(".ba-sidenav")[:right] - 1
        card = rect(".ba-conversation")
        expect(dock[:left]).to be_within(2).of(card[:left])
        expect(dock[:right]).to be_within(2).of(card[:right])
      end

      scroll_to_bottom
      expect(tappable?(".ba-thread-back__link")).to be true
      expect(rect(".ba-thread-back__link")[:bottom]).to be <= rect(".ba-thread-dock__panel")[:top]
      expect(rect(".ba-bubbles > li:last-child")[:bottom]).to be <= rect(".ba-thread-dock__panel")[:top]
      expect(horizontal_overflow).to be <= 0
      shot("thread_dock_bottom_#{key}")
    end

    it "#{label}: 「メッセージを書く」は薄い水色に濃い青の文字で、ホバー・押下・キーボードフォーカスを見分けられる" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)
      click_button "入力欄を隠す"

      button = find_button("メッセージを書く")
      style = lambda do
        button.evaluate_script("(function (s, i) { return { bg: s.backgroundColor, color: s.color, icon: i.color, shadow: s.boxShadow }; })" \
                               "(getComputedStyle(this), getComputedStyle(this.querySelector('i')))")
      end
      page.driver.browser.action.move_to_location(5, 5).perform
      normal = style.call
      expect(normal).to include("bg" => "rgb(230, 245, 252)", "color" => "rgb(29, 79, 179)", "icon" => "rgb(29, 79, 179)")
      shot("thread_dock_show_normal_#{key}")

      button.hover
      hover = style.call
      expect(hover["bg"]).not_to eq normal["bg"]
      shot("thread_dock_show_hover_#{key}")

      page.driver.browser.action.click_and_hold(button.native).perform
      expect([normal["bg"], hover["bg"]]).not_to include(style.call["bg"])
      shot("thread_dock_show_active_#{key}")
      page.driver.browser.action.move_to_location(5, 5).release.perform

      # キーボードで隠すと、フォーカスは「メッセージを書く」へ移る。
      visit business_project_thread_path(project, thread_record)
      find_button("入力欄を隠す").send_keys(:enter)
      button = find_button("メッセージを書く")
      expect(button.evaluate_script("this.matches(':focus-visible')")).to be true
      expect(style.call["shadow"]).not_to eq normal["shadow"]
      shot("thread_dock_show_focus_#{key}")
    end

    it "#{label}: 長文は上限の高さで止まって入力欄の中でスクロールし、隠しても本文・選んだファイルは残る" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      textarea = find("[data-thread-dock] .business-composer__textarea")
      one_line = textarea.evaluate_script("this.getBoundingClientRect().height")
      textarea.send_keys("2行目まで")
      long_text = (1..40).map { |n| "#{n}行目の長い文章です。" }.join("\n")
      textarea.set(long_text)
      page.execute_script("arguments[0].dispatchEvent(new Event('input', { bubbles: true }))", textarea)

      size = textarea.evaluate_script("({ height: this.getBoundingClientRect().height, scroll: this.scrollHeight, client: this.clientHeight })")
      expect(size["height"]).to be > one_line
      expect(size["height"]).to be <= 201
      expect(size["scroll"]).to be > size["client"]
      expect(rect(".ba-thread-dock__panel")[:height]).to be < page.evaluate_script("window.innerHeight") * 0.6
      shot("thread_dock_long_text_#{key}")

      attach_file "project_chat[attachments][]", Rails.root.join("spec/fixtures/files/business_chat/photo.png"), make_visible: true
      expect(page).to have_css(".business-composer__file", text: "photo.png")

      # 読んでいる位置は開閉で動かさない。
      page.execute_script("window.scrollTo(0, 200)")
      before_scroll = scroll_y
      click_button "入力欄を隠す"
      expect(page).to have_no_css(".ba-thread-dock__panel", visible: true)
      expect(page).to have_button("メッセージを書く")
      expect(scroll_y).to eq before_scroll
      expect(page.evaluate_script("document.activeElement.textContent.trim()")).to eq "メッセージを書く"
      shot("thread_dock_hidden_#{key}")

      click_button "メッセージを書く"
      expect(page).to have_css(".ba-thread-dock__panel", visible: true)
      expect(scroll_y).to eq before_scroll
      expect(find("[data-thread-dock] .business-composer__textarea").value).to eq long_text
      expect(page).to have_css(".business-composer__file", text: "photo.png")
      expect(page.evaluate_script("document.activeElement.classList.contains('business-composer__textarea')")).to be true

      click_button "送信"
      expect(page).to have_text("送信しました")
      chat = ProjectChat.order(:id).last
      expect(chat.body.gsub("\r\n", "\n")).to eq long_text
      expect(chat.attachments.map { |file| file.filename.to_s }).to eq ["photo.png"]
      # 送った投稿の位置へ戻る(画面内に見えていて、入力欄に隠れていない)。
      expect(page).to have_css("#post-project_chat-#{chat.id}")
      bubble = rect("#post-project_chat-#{chat.id}")
      expect(bubble[:top]).to be < rect(".ba-thread-dock__panel")[:top]
    end
  end

  it "スマホ: 入力中は下部ナビを隠し、入力欄を画面の下端に寄せる" do
    sign_in_via_business_form(me)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)

    find("[data-thread-dock] .business-composer__textarea").click
    expect(page).to have_css("body.ba-is-typing")
    expect(rect(".ba-thread-dock__panel")[:bottom]).to be_within(2).of(page.evaluate_script("window.innerHeight"))
  end

  it "スレッドを閲覧できない人には入力欄も表示されない" do
    outsider = create(:customer, domain_name: "business", onboarding_done: true)
    CommunityCustomer.create!(community: community, customer: outsider)
    sign_in_via_business_form(outsider)

    visit business_project_thread_path(project, thread_record)

    expect(page).to have_no_css("[data-thread-dock]")
    expect(page).to have_no_css(".business-composer__textarea")
  end
end
