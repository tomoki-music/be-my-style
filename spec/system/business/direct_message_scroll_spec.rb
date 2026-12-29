require "rails_helper"

# 個別メッセージの会話を開いたときの最新への移動・「一番上へ」「一番下へ」「一覧に戻る」を、スマホ幅と PC 幅の実ブラウザ(ヘッドレス)で確認する。
# ソフトウェアキーボードの開閉はヘッドレスでは再現できない(実機で確認する)。データはすべて架空。
RSpec.describe "Business 個別メッセージの表示位置(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "とても長い名前のオーナーさんです", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "企画部") }
  let(:conversation) { BusinessDirectConversation.find_or_start!(owner, member) }
  let!(:messages) do
    [owner, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    30.times.map { |i| conversation.messages.create!(customer: (i.even? ? owner : member), body: "#{i + 1}件目です。" * 8) }
  end

  def open_conversation(viewport, anchor: nil)
    visit new_business_customer_session_path
    fill_in "customer_email", with: member.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
    instance_exec(&viewport)
    visit business_direct_message_path(conversation, anchor: anchor)
    expect(page).to have_css("[data-dm-messages]")
  end

  # 要素が、上部バー・会話の見出し・下部ナビに隠れずに全部見えているか。
  def fully_visible?(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var r = document.querySelector(#{selector.to_json}).getBoundingClientRect();
        var range = window.BusinessScrollAnchor.visibleRange();
        return r.top >= range.top - 1 && r.bottom <= range.bottom + 1;
      })()
    JS
  end

  def wait_until_visible(selector)
    Timeout.timeout(5) { sleep 0.05 until fully_visible?(selector) }
  rescue Timeout::Error
    raise "#{selector} が見える位置へ移動しない"
  end

  def bubble(message)
    "#dm-message-#{message.id}"
  end

  # 画像の読み込みなどで、最新より上のメッセージの高さが後から変わった状態を作る。
  def grow_first_message(height)
    page.execute_script("document.querySelector(#{bubble(messages.first).to_json}).style.paddingBottom = '#{height}px'")
    sleep 0.3
  end

  def scroll_y
    page.evaluate_script("Math.round(window.scrollY)")
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    it "#{label}: 開くと最新と入力欄が見え、後から高さが変わっても最新のまま。「一番上へ」で先頭へ移り、最新へ戻されない" do
      open_conversation(viewport)
      wait_until_visible(bubble(messages.last))
      expect(fully_visible?("[data-dm-compose] .business-composer__submit")).to be true
      page.save_screenshot(Rails.root.join("tmp/screenshots/dm_latest_#{label == 'PC' ? 'pc' : 'sp'}.png").to_s)

      before = scroll_y
      grow_first_message(500)
      expect(scroll_y).to be > before + 400
      wait_until_visible(bubble(messages.last))

      # 「一番上へ」は最新を見ている状態でも画面上部にあり、送信ボタン・下部ナビと重ならない。
      expect(find("[data-dm-top]")["aria-label"]).to include("一番上へ")
      overlap = page.evaluate_script(<<~JS)
        ["[data-dm-compose] .business-composer__submit", ".ba-bottomnav"].some(function (selector) {
          var a = document.querySelector("[data-dm-top]").getBoundingClientRect();
          var b = document.querySelector(selector).getBoundingClientRect();
          return b.height > 0 && a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
        })
      JS
      expect(overlap).to be false
      grow_first_message(0)
      find("[data-dm-top]").click
      wait_until_visible(bubble(messages.first))
      expect(page.evaluate_script("document.activeElement.id")).to eq "dm-message-#{messages.first.id}"
      grow_first_message(200)
      expect(page.evaluate_script("document.querySelector(#{bubble(messages.first).to_json}).getBoundingClientRect().top")).to be_between(0, 400)
      page.save_screenshot(Rails.root.join("tmp/screenshots/dm_top_#{label == 'PC' ? 'pc' : 'sp'}.png").to_s)
      expect(page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")).to be <= 0
    end
  end

  { "スマホ(375px)" => -> { use_mobile_viewport(width: 375, height: 812) }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    it "#{label}: 「一番下へ」で最新へ戻り、その後に過去を読むと最新へ戻さない。最下部の「一覧に戻る」は隠れず押せる" do
      open_conversation(viewport)
      wait_until_visible(bubble(messages.last))
      find("[data-dm-top]").click
      wait_until_visible(bubble(messages.first))
      expect(page.evaluate_script("document.querySelector('[data-dm-bottom]').getBoundingClientRect().top >= 0")).to be true
      name_width = page.evaluate_script("document.querySelector('.ba-dm-header .ba-page-title').clientWidth")
      expect(name_width).to be >= 90
      page.save_screenshot(Rails.root.join("tmp/screenshots/dm_jumps_#{label == 'PC' ? 'pc' : 'sp'}.png").to_s)

      find("[data-dm-bottom]").click
      wait_until_visible(bubble(messages.last))
      expect(page.evaluate_script("document.activeElement.id")).to eq "dm-message-#{messages.last.id}"
      grow_first_message(500)
      wait_until_visible(bubble(messages.last))

      page.execute_script("window.scrollTo(0, 600)")
      sleep 0.2
      grow_first_message(800)
      expect(fully_visible?(bubble(messages.last))).to be false

      page.execute_script("window.scrollTo(0, document.documentElement.scrollHeight)")
      sleep 0.2
      expect(fully_visible?(".ba-thread-back__link")).to be true
      page.save_screenshot(Rails.root.join("tmp/screenshots/dm_back_#{label == 'PC' ? 'pc' : 'sp'}.png").to_s)
      find(".ba-thread-back__link", text: "一覧に戻る").click
      expect(page).to have_current_path(business_direct_messages_path)
    end
  end

  it "過去のメッセージを読み始めた後(スクロールバーなど、操作の種類が分からない移動も含む)は、高さが変わっても最新へ戻さない" do
    open_conversation(-> { use_desktop_viewport })
    wait_until_visible(bubble(messages.last))
    page.execute_script("window.scrollTo(0, 600)")
    sleep 0.2
    grow_first_message(300)
    expect(fully_visible?(bubble(messages.last))).to be false
    expect(scroll_y).to be <= 950
  end

  it "メッセージを指定したリンクでは、最新ではなく指定のメッセージへ移動する" do
    open_conversation(-> { use_mobile_viewport }, anchor: "dm-message-#{messages[9].id}")
    wait_until_visible(bubble(messages[9]))
    grow_first_message(300)
    expect(fully_visible?(bubble(messages[9]))).to be true
    expect(fully_visible?(bubble(messages.last))).to be false
  end

  it "キーボードの Enter でも「一番上へ」を使える" do
    open_conversation(-> { use_desktop_viewport })
    wait_until_visible(bubble(messages.last))
    find("[data-dm-top]").send_keys(:enter)
    wait_until_visible(bubble(messages.first))
  end

  it "ナビの「メッセージ」から一覧を開いたときは先頭のまま。会話は一覧から開いても最新へ移動する" do
    25.times do |i|
      partner = create(:customer, name: "相手#{i}", domain_name: "business")
      BusinessDirectConversation.find_or_start!(partner, member).messages.create!(customer: partner, body: "連絡", created_at: 1.day.ago)
    end
    open_conversation(-> { use_mobile_viewport })
    find(".ba-bottomnav a[href='#{business_direct_messages_path}']").click
    expect(page).to have_css("h1", text: "メッセージ")
    sleep 0.3
    expect(scroll_y).to eq 0
    page.save_screenshot(Rails.root.join("tmp/screenshots/dm_index_sp.png").to_s)
    find("a.ba-dm-list__item[href='#{business_direct_message_path(conversation)}']").click
    expect(page).to have_css("[data-dm-messages]")
    wait_until_visible(bubble(messages.last))
  end

  it "運営者には会話と、新しく送れる相手が分かれて出る(スマホ幅ではみ出さない)" do
    create(:customer, name: "まだ話していない長い名前のメンバー", domain_name: "business").tap { |c| CommunityCustomer.create!(community: community, customer: c) }
    visit new_business_customer_session_path
    fill_in "customer_email", with: owner.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
    use_mobile_viewport(width: 375, height: 812)
    visit business_direct_messages_path
    expect(page).to have_css("#dm-conversations .ba-dm-list__item", count: 1)
    expect(page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")).to be <= 0
    page.save_screenshot(Rails.root.join("tmp/screenshots/dm_index_owner_sp.png").to_s)
    find("#dm-recipients button[aria-label='まだ話していない長い名前のメンバーさんにメッセージを始める']", text: "始める").click
    expect(page).to have_current_path(%r{\A/business/messages/\d+\z}, wait: 10)
    expect(page).to have_css("h1", text: "まだ話していない長い名前のメンバー")
  end
end
