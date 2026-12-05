require "rails_helper"

# スレッドの「スレッド一覧へ」ボタン・リアクションした人のダイアログ・@ALL・スレッドの案内を、スマホ幅と PC 幅の実ブラウザで確認する。
# データはすべて架空。
RSpec.describe "Business スレッドの改善(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let!(:schedule_thread) { ProjectThread.create!(project: project, customer: owner, title: "日程調整") }

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
    6.times do |i|
      ProjectChat.create!(project: project, project_thread: thread_record, customer: (i.even? ? member : owner), content_format: :plain,
                          body: "#{i + 1}件目の投稿です。" * 5)
    end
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

  def shot(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  # ページの最後までスクロールしたとき、要素の中心を押すとその要素(の子孫)が押されるか(下部ナビなどに隠れていないか)。
  def tappable?(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var el = document.querySelector(#{selector.to_json});
        window.scrollTo(0, document.documentElement.scrollHeight);
        var r = el.getBoundingClientRect();
        var hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
        return !!hit && (hit === el || el.contains(hit)) && r.bottom <= window.innerHeight;
      })()
    JS
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    key = label == "スマホ" ? "sp" : "pc"

    it "#{label}: 「スレッド一覧へ」は入力欄・スタンプの下にあり、下部ナビに隠れず押せる" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)
      expect(page).to have_css("[data-thread-unread]")
      # 開くと最新の投稿へ移動する(business/thread_unread.js)。固定の入力欄の位置はスクロール量で変わるので、先頭に戻して比べる。
      sleep 0.3
      page.execute_script("window.dispatchEvent(new WheelEvent('wheel', { deltaY: -100 })); window.scrollTo(0, 0);")

      positions = page.evaluate_script(<<~JS)
        (function () {
          function top(sel) { return document.querySelector(sel).getBoundingClientRect().top + window.scrollY; }
          return { compose: top(".ba-conversation__compose"), back: top(".ba-thread-back") };
        })()
      JS
      expect(positions["back"]).to be > positions["compose"]
      expect(tappable?(".ba-thread-back__link")).to be true
      expect(horizontal_overflow).to be <= 0
      shot("thread_back_button_#{key}")

      # 入力欄にフォーカスした後も、スクロールで届く位置にある(ソフトウェアキーボードそのものはヘッドレスでは再現できない)。
      find("textarea[data-mention-candidates-url]").click
      expect(tappable?(".ba-thread-back__link")).to be true
      find(".ba-thread-back__link").click
      expect(page).to have_current_path(business_project_threads_path(project))
    end

    it "#{label}: 一覧ボタンでリアクションした人を種類ごとに確認でき、確認しても付け外しは起きない" do
      chat = ProjectChat.order(:id).first
      ProjectChatReaction.create!(project_chat: chat, customer: owner, reaction_type: "heart")
      ProjectChatReaction.create!(project_chat: chat, customer: member, reaction_type: "eyes")

      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      within("#post-project_chat-#{chat.id}") { find("a.ba-reaction-who").click }
      within("dialog.ba-reactors-dialog[open]") do
        expect(page).to have_css(".ba-reactors__group", count: 2, wait: 10)
        expect(page).to have_css(".ba-reactors__group", text: "ハート")
        expect(page).to have_css(".ba-reactors__group", text: "オーナー")
        expect(page).to have_css(".ba-reactors__group", text: "見ました")
        expect(page).to have_css(".ba-reactors__group img", count: 2)
      end
      expect(horizontal_overflow).to be <= 0
      shot("reactors_dialog_#{key}")
      find("[data-reactors-close]").click
      expect(page).to have_no_css("dialog.ba-reactors-dialog[open]")
      expect(chat.reactions.order(:id).pluck(:customer_id, :reaction_type)).to eq [[owner.id, "heart"], [member.id, "eyes"]]

      # 付け外しは従来どおり。付けると一覧ボタンが出て、自分も一覧に入る。
      other = ProjectChat.order(:id).second
      within("#post-project_chat-#{other.id}") do
        expect(page).to have_no_css("a.ba-reaction-who", visible: :visible)
        find(".ba-reaction[data-reaction-type='tada']").click
        expect(page).to have_css(".ba-reaction.is-mine[data-reaction-type='tada']")
        find("a.ba-reaction-who").click
      end
      expect(page).to have_css("dialog[open] .ba-reactors__group", text: "わたし", wait: 10)
    end

    it "#{label}: @ で「ALL（参加者全員）」を選んで送ると @ALL の目印で表示され、参加者全員がメンションされる" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      textarea = find("textarea[data-mention-candidates-url]")
      textarea.click
      textarea.send_keys("@")
      expect(page).to have_css(".mention-autocomplete-item", text: "ALL（参加者全員）", wait: 10)
      shot("mention_all_candidate_#{key}")
      find(".mention-autocomplete-item", text: "ALL（参加者全員）").click
      textarea.send_keys("集合です")
      expect(textarea.value).to eq "@ALL 集合です"

      click_button "送信"
      expect(page).to have_css(".ba-bubble--mine .ba-mention", text: "@ALL", wait: 10)
      chat = ProjectChat.order(:id).last
      expect(chat.body).to eq "[@ALL](customer:all) 集合です"
      expect(chat.mentions.pluck(:customer_id)).to contain_exactly(owner.id, member.id)
      expect(Notification.where(project_chat_id: chat.id).pluck(:visited_id)).to contain_exactly(owner.id, member.id)
    end

    it "#{label}: オーナーがスレッドを案内すると、参加者のプロジェクト画面に出て、タップでそのスレッドへ進む" do
      sign_in_via_business_form(owner)
      instance_exec(&viewport)
      visit business_project_thread_path(project, schedule_thread)
      click_link "このスレッドを案内する"
      expect(page).to have_select("project_announcement_project_thread_id", selected: "日程調整")
      fill_in "project_announcement_message", with: "来週の日程を決めます"
      expect(horizontal_overflow).to be <= 0
      shot("announcement_form_#{key}")
      click_button "案内する"
      expect(page).to have_current_path(business_project_thread_path(project, schedule_thread))
      expect(page).to have_text("スレッドを案内しました（2人に通知）")

      Capybara.reset_sessions!
      sign_in_via_business_form(member)
      instance_exec(&viewport)
      visit business_project_path(project)
      expect(page).to have_css("#threads .ba-announcement", text: "日程調整")
      expect(page).to have_css("#threads .ba-announcement", text: "来週の日程を決めます")
      expect(horizontal_overflow).to be <= 0
      shot("project_show_announcement_#{key}")
      find("#threads .ba-announcement__link").click
      expect(page).to have_current_path(business_project_thread_path(project, schedule_thread))
    end
  end
end
