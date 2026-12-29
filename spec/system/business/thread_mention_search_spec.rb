require "rails_helper"

# スレッドの @メンションを、入力した文字で絞り込んで選ぶ操作を実ブラウザ(ヘッドレス)で確認する。
# 日本語変換は CDP の変換中テキストと、変換中のキーイベントで再現する(実際の IME は実機で確認する)。データはすべて架空。
RSpec.describe "Business スレッドのメンションの絞り込み(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let!(:members) do
    %w[Alice やまだ花子 やまもと太郎].map { |name| create(:customer, name: name, domain_name: "business") }.tap do |list|
      [owner, me, *list].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
      [me, *list].each { |customer| ProjectMember.create!(project: project, customer: customer) }
    end
  end

  def open_thread(viewport = -> { use_desktop_viewport })
    visit new_business_customer_session_path
    fill_in "customer_email", with: me.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
    instance_exec(&viewport)
    page.execute_script("window.localStorage.clear(); window.sessionStorage.clear();")
    visit business_project_thread_path(project, thread_record)
    textarea.click
  end

  def textarea
    find("[data-thread-dock] .business-composer__textarea")
  end

  def type(text)
    if textarea.value.present?
      page.execute_script("document.querySelector('[data-thread-dock] .business-composer__textarea').select()")
      textarea.send_keys(:backspace)
    end
    expect(page).to have_no_css(".mention-autocomplete-item")
    textarea.send_keys(text)
  end

  def expect_candidates(*names)
    expect(page).to have_css(".mention-autocomplete-item", count: names.size, wait: 10)
    expect(all(".mention-autocomplete-display-name").map(&:text)).to eq names
  end

  def active_name
    find(".mention-autocomplete-item.is-active .mention-autocomplete-display-name").text
  end

  def submit
    click_button "送信"
    expect(page).to have_css(".ba-bubble", wait: 10)
    ProjectChat.order(:id).last
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    it "#{label}: @a・@AL・@all・全角の＠・個人名で絞り込み、押して選べる" do
      open_thread(viewport)
      type("@")
      expect(page).to have_css(".mention-autocomplete-item", count: 5, wait: 10) # ALL と、自分以外の参加者4人
      { "@a" => ["ALL（参加者全員）", "Alice"], "@AL" => ["ALL（参加者全員）", "Alice"], "@all" => ["ALL（参加者全員）"],
        "＠ａｌｌ" => ["ALL（参加者全員）"], "@ali" => ["Alice"], "＠やま" => %w[やまだ花子 やまもと太郎] }.each do |text, names|
        type(text)
        expect_candidates(*names)
      end
      find(".mention-autocomplete-item", text: "やまもと太郎").click
      expect(textarea.value).to eq "@やまもと太郎 "

      type("＠all")
      expect_candidates("ALL（参加者全員）")
      page.save_screenshot(Rails.root.join("tmp/screenshots/mention_all_#{label == 'PC' ? 'pc' : 'sp'}.png").to_s)
      find(".mention-autocomplete-item").click
      expect(textarea.value).to eq "@ALL "
      textarea.send_keys("集合です")
      chat = submit
      expect(chat.body).to eq "[@ALL](customer:all) 集合です"
      expect(chat.mentions.map(&:customer_id)).to match_array([owner, *members].map(&:id))
    end
  end

  it "候補を選ばずに「@all」「＠ALL」と書いて送っても、誰もメンションしない" do
    open_thread
    type("@all ＠ALL ")
    textarea.send_keys("と書いただけ")
    chat = submit
    expect(chat.body).to eq "@all ＠ALL と書いただけ"
    expect(chat.mentions).to be_empty
  end

  it "上下キーで選んだ行は保たれ、Enter で確定する。Escape では入力を残して閉じる" do
    open_thread
    type("@やま")
    expect_candidates("やまだ花子", "やまもと太郎")
    textarea.send_keys(:arrow_down)
    sleep 0.6 # 候補の取り直し(200ms 後)で先頭へ戻らないこと
    expect(active_name).to eq "やまもと太郎"
    textarea.send_keys(:enter)
    expect(textarea.value).to eq "@やまもと太郎 "
    textarea.send_keys("さん")
    expect(textarea.value).to eq "@やまもと太郎 さん"

    type("@al")
    expect_candidates("ALL（参加者全員）", "Alice")
    textarea.send_keys(:escape)
    expect(page).to have_no_css(".mention-autocomplete-item")
    sleep 0.4
    expect(page).to have_no_css(".mention-autocomplete-item")
    expect(textarea.value).to eq "@al"
  end

  it "続けて打った文字の候補が届く前の Enter では、古い先頭(ALL)を確定しない" do
    open_thread
    type("@")
    expect(page).to have_css(".mention-autocomplete-item", count: 5, wait: 10)
    textarea.send_keys("やま", :enter)
    expect(textarea.value).to eq "@やま"
    expect_candidates("やまだ花子", "やまもと太郎")
  end

  it "日本語変換中も候補を絞り込み、変換中の Enter では候補を確定も送信もしない" do
    open_thread
    type("＠")
    expect(page).to have_css(".mention-autocomplete-item", count: 5, wait: 10)
    page.driver.browser.execute_cdp("Input.imeSetComposition", text: "やまも", selectionStart: 3, selectionEnd: 3)
    expect_candidates("やまもと太郎")

    # 変換中(isComposing)と、変換を確定する Safari の Enter(keyCode 229)。
    prevented = page.evaluate_script(<<~JS)
      [{ isComposing: true, keyCode: 13 }, { isComposing: false, keyCode: 229 }].map(function (options) {
        var event = new KeyboardEvent("keydown", Object.assign({ key: "Enter", bubbles: true, cancelable: true }, options));
        document.querySelector("[data-thread-dock] .business-composer__textarea").dispatchEvent(event);
        return event.defaultPrevented;
      })
    JS
    expect(prevented).to eq [false, false]
    expect(textarea.value).to eq "＠やまも"
    expect_candidates("やまもと太郎")

    page.driver.browser.execute_cdp("Input.insertText", text: "やまも")
    expect(textarea.value).to eq "＠やまも"
    expect_candidates("やまもと太郎")
    textarea.send_keys(:enter)
    expect(textarea.value).to eq "@やまもと太郎 "
    expect(ProjectChat.count).to eq 0
  end
end
