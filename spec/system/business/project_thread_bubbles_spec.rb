require "rails_helper"

# スレッドの吹き出し表示・リアクション・@メンションを、スマホ幅と PC 幅の実ブラウザで確認する。データはすべて架空。
RSpec.describe "Business スレッドの吹き出し・リアクション・メンション(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤とても長い名前のメンバーさん", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作") }
  let(:thread_record) { ProjectThread.general_for!(project) }

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
    ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain,
                        body: "長い文章の確認です。" * 30 + "\nhttps://example.com/#{'very-long-path-' * 30}")
    ProjectChat.create!(project: project, project_thread: thread_record, customer: me, content_format: :plain,
                        body: "自分の投稿です\n" + "x" * 300)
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

  # 吹き出しの中身(長文・長い URL)が吹き出しの外へはみ出していないか。
  def bubble_overflows
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".ba-bubble__body")).filter(function (el) {
        return el.scrollWidth - el.clientWidth > 1;
      }).length
    JS
  end

  def bubble_side(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var bubble = document.querySelector("#{selector} .ba-bubble__body").getBoundingClientRect();
        var list = document.querySelector(".ba-bubbles").getBoundingClientRect();
        // 自分の吹き出しは右端にそろう。相手の吹き出しは左(アバターの右)から始まり、右端には付かない。
        if (Math.abs(list.right - bubble.right) <= 2) return "right";
        return (bubble.left - list.left) <= 60 ? "left" : "unknown";
      })()
    JS
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    it "#{label}: 自分は右・相手は左(名前付き)に並び、長文・長い URL がはみ出さない。リアクションの付け外しが画面に反映される" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      expect(page).to have_css(".ba-bubble", count: 2)
      others = ProjectChat.find_by!(customer: member)
      mine = ProjectChat.find_by!(customer: me)
      expect(bubble_side("#post-project_chat-#{others.id}")).to eq "left"
      expect(bubble_side("#post-project_chat-#{mine.id}")).to eq "right"
      expect(page).to have_css("#post-project_chat-#{others.id} .ba-bubble__name", text: member.name)
      expect(horizontal_overflow).to be <= 0
      expect(bubble_overflows).to eq 0

      within("#post-project_chat-#{others.id}") do
        find(".ba-reaction[data-reaction-type='heart']").click
        expect(page).to have_css(".ba-reaction.is-mine[data-reaction-type='heart'] .ba-reaction__count", text: "1")
        find(".ba-reaction[data-reaction-type='tada']").click
        expect(page).to have_css(".ba-reaction.is-mine[data-reaction-type='tada']")
        expect(page).to have_no_css(".ba-reaction.is-mine[data-reaction-type='heart']")
        find(".ba-reaction[data-reaction-type='tada']").click
        expect(page).to have_no_css(".ba-reaction.is-mine")
      end
      expect(others.reactions.count).to eq 0
      expect(page).to have_current_path(business_project_thread_path(project, thread_record))
    end

    it "#{label}: @ で参加メンバーを選んで送ると、メンションの目印付きで表示され、相手に通知が届く" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      textarea = find("textarea[data-mention-candidates-url]")
      textarea.click
      textarea.send_keys("@佐藤")
      expect(page).to have_css(".mention-autocomplete-item", text: member.name, wait: 10)
      expect(page).to have_no_css(".mention-autocomplete-item", text: "わたし")
      find(".mention-autocomplete-item", text: member.name).click
      textarea.send_keys("確認お願いします")
      expect(textarea.value).to eq "@#{member.name} 確認お願いします"

      click_button "送信"
      expect(page).to have_css(".ba-bubble--mine .ba-mention", text: "@#{member.name}", wait: 10)
      chat = ProjectChat.order(:id).last
      expect(chat.body).to eq "[@#{member.name}](customer:#{member.id}) 確認お願いします"
      expect(chat.mentions.pluck(:customer_id)).to eq [member.id]
      expect(Notification.where(project_chat_id: chat.id, visited_id: member.id).count).to eq 1
      expect(horizontal_overflow).to be <= 0
    end
  end
end
