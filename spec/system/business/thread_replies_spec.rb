require "rails_helper"

# スレッドのメッセージへの返信を、スマホ幅と PC 幅の実ブラウザ(ヘッドレス)で確認する。データはすべて架空。
RSpec.describe "Business スレッドの返信(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let!(:original) do
    ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain,
                        body: "最初のデザイン案です。ご確認ください。")
  end

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
    10.times do |i|
      ProjectChat.create!(project: project, project_thread: thread_record, customer: owner, content_format: :plain,
                          body: "#{i + 2}件目の投稿です。" * 6)
    end
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def textarea
    find("[data-thread-dock] .business-composer__textarea")
  end

  def scroll_y
    page.evaluate_script("window.scrollY")
  end

  def in_viewport?(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var r = document.querySelector(#{selector.to_json}).getBoundingClientRect();
        var dock = document.querySelector('.ba-thread-dock__panel');
        var bottom = dock && !dock.hidden ? dock.getBoundingClientRect().top : window.innerHeight;
        return r.top >= 0 && r.top < bottom;
      })()
    JS
  end

  def shot(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    key = label == "スマホ" ? "sp" : "pc"

    it "#{label}: 返信を押すと入力欄に返信先が出て、取り消し・送信ができ、引用から元のメッセージへ移動して強調される" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      # 返信を押しても読んでいる位置は動かない。
      page.execute_script("document.getElementById('post-project_chat-#{original.id}').scrollIntoView({ block: 'center' })")
      before_scroll = scroll_y
      within("#post-project_chat-#{original.id}") { click_link "返信" }
      expect(page).to have_css("[data-composer-reply]", visible: true, text: "佐藤メンバーさんへの返信")
      expect(page).to have_css("[data-composer-reply-excerpt]", text: "最初のデザイン案です。ご確認ください。")
      expect(scroll_y).to eq before_scroll
      expect(page.evaluate_script("document.activeElement.classList.contains('business-composer__textarea')")).to be true
      shot("thread_reply_composer_#{key}")

      # 取り消すと通常の投稿に戻る。
      click_button "返信をやめる"
      expect(page).to have_no_css("[data-composer-reply]", visible: true)
      expect(find("input[name='project_chat[reply_to_id]']", visible: :all).value).to eq ""

      # 入力欄を隠していても、返信を押すと開く。
      click_button "入力欄を隠す"
      within("#post-project_chat-#{original.id}") { click_link "返信" }
      expect(page).to have_css(".ba-thread-dock__panel", visible: true)
      textarea.set("確認しました。修正版を作ります。")
      click_button "送信"
      expect(page).to have_text("送信しました")

      reply = ProjectChat.order(:id).last
      expect(reply.reply_to).to eq original
      expect(page).to have_no_css("[data-composer-reply]", visible: true)
      within("#post-project_chat-#{reply.id}") do
        expect(page).to have_css(".ba-bubble__quote", text: "佐藤メンバー")
        expect(page).to have_css(".ba-bubble__quote", text: "最初のデザイン案です。")
      end
      shot("thread_reply_bubble_#{key}")

      find("#post-project_chat-#{reply.id} .ba-bubble__quote").click
      expect(page).to have_css("#post-project_chat-#{original.id}.is-reply-highlighted")
      expect(page).to have_current_path(business_project_thread_path(project, thread_record))
      sleep 0.8 # なめらかなスクロールが終わるのを待つ
      expect(in_viewport?("#post-project_chat-#{original.id}")).to be true
      shot("thread_reply_jump_#{key}")
    end
  end

  it "スタンプでも返信でき、送った後は返信先が外れる" do
    sign_in_via_business_form(me)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)

    within("#post-project_chat-#{original.id}") { click_link "返信" }
    find(".stamp-picker__toggle").click
    accept_confirm { first(".stamp-choice").click }
    expect(page).to have_text("送信しました")

    stamp = ProjectChat.order(:id).last
    expect(stamp.stamp_type).to be_present
    expect(stamp.reply_to).to eq original
    expect(page).to have_css("#post-project_chat-#{stamp.id} .ba-bubble__quote", text: "佐藤メンバー")
  end

  it "元のメッセージが同じページに無いときに使うリンク(元のメッセージの位置付き)で開くと、その投稿を強調する" do
    reply = ProjectChat.create!(project: project, project_thread: thread_record, customer: me, body: "返信です", reply_to: original)
    sign_in_via_business_form(me)
    use_desktop_viewport
    visit business_project_threads_path(project)

    href = business_project_thread_path(project, thread_record, anchor: "post-project_chat-#{original.id}")
    visit href

    expect(page).to have_css("#post-project_chat-#{original.id}.is-reply-highlighted")
    expect(find("#post-project_chat-#{reply.id} .ba-bubble__quote")[:href]).to end_with(href)
  end

  it "元のメッセージが削除された返信は「元のメッセージは削除されました」と表示し、押しても移動しない" do
    reply = ProjectChat.create!(project: project, project_thread: thread_record, customer: me, body: "返信です", reply_to: original)
    original.destroy!
    sign_in_via_business_form(me)
    visit business_project_thread_path(project, thread_record)

    expect(page).to have_css("#post-project_chat-#{reply.id} .ba-bubble__quote--deleted", text: "元のメッセージは削除されました")
    expect(page).to have_no_text("最初のデザイン案です。")
  end
end
