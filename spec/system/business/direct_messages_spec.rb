require "rails_helper"

# 運営者がメンバー管理画面から個別メッセージを始め、メンバーが通知から開いて返信する流れを、スマホ幅と PC 幅で確認する。
RSpec.describe "Business 個別メッセージ(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "とても長い名前のメンバーさん", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "企画部") }

  before do
    CommunityCustomer.create!(community: community, customer: owner)
    CommunityCustomer.create!(community: community, customer: member)
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  def bubble_overflows
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".ba-bubble__body")).filter(function (el) {
        return el.scrollWidth - el.clientWidth > 1;
      }).length
    JS
  end

  # 自分の吹き出しは右端にそろい、相手の吹き出しは左(アバターの右)から始まる。
  def bubble_sides
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".ba-bubble")).map(function (el) {
        var bubble = el.querySelector(".ba-bubble__body").getBoundingClientRect();
        var list = document.querySelector(".ba-bubbles").getBoundingClientRect();
        var side = Math.abs(list.right - bubble.right) <= 2 ? "right" : ((bubble.left - list.left) <= 60 ? "left" : "unknown");
        return [el.classList.contains("ba-bubble--mine"), side];
      })
    JS
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    it "#{label}: 運営者がメンバー管理から始め、メンバーが通知から開いて返信できる。長文・長い URL がはみ出さない" do
      sign_in_via_business_form(owner)
      instance_exec(&viewport)
      visit business_permits_path(community)
      find("button[aria-label=\"#{member.name}さんにメッセージを送る\"]").click

      # 会話の作成(リクエストの完了)を画面の遷移で待ってから DB を見る。
      expect(page).to have_current_path(%r{\A/business/messages/\d+\z}, wait: 10)
      conversation = BusinessDirectConversation.between(owner, member)
      expect(page).to have_current_path(business_direct_message_path(conversation))
      expect(page).to have_css("h1", text: member.name)
      find("textarea.business-composer__textarea").set("来週の打ち合わせの件です。" * 15 + "\nhttps://example.com/#{'long-path-' * 30}")
      click_button "送信"
      expect(page).to have_css(".ba-bubble--mine .ba-bubble__body", text: "来週の打ち合わせの件です。", wait: 10)
      expect(horizontal_overflow).to be <= 0
      expect(bubble_overflows).to eq 0

      Capybara.reset_session!
      sign_in_via_business_form(member)
      instance_exec(&viewport)
      visit business_notifications_path
      click_link "オーナーから個別メッセージが届きました"
      expect(page).to have_current_path(business_direct_message_path(conversation), wait: 10)
      expect(page).to have_css(".ba-bubble:not(.ba-bubble--mine) .ba-bubble__name", text: "オーナー")
      find("textarea.business-composer__textarea").set("承知しました。よろしくお願いします。")
      click_button "送信"
      expect(page).to have_css(".ba-bubble--mine", text: "承知しました。", wait: 10)
      expect(bubble_sides).to eq [[false, "left"], [true, "right"]]
      expect(bubble_overflows).to eq 0
      expect(horizontal_overflow).to be <= 0
      expect(conversation.messages.pluck(:customer_id)).to eq [owner.id, member.id]

      visit business_direct_messages_path
      expect(page).to have_link(href: business_direct_message_path(conversation))
      expect(horizontal_overflow).to be <= 0
    end
  end
end
