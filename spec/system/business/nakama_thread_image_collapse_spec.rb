require "rails_helper"

# プロジェクトのカバー常時表示・スレッドのイメージ画像・スレッド一覧とメンバーの折りたたみ・「スレッド一覧へ」の位置を、
# スマホ幅と PC 幅の実ブラウザで確認する。データはすべて架空。
RSpec.describe "Business スレッドのイメージ画像と折りたたみ(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let!(:thread_record) do
    ProjectThread.create!(project: project, customer: me, title: "とても長いタイトルのスレッドでも読みやすく表示されるかを確認するための話題",
                          description: "デザインの相談をする場所です。", pinned_at: Time.current)
  end
  let!(:plain_thread) { ProjectThread.create!(project: project, customer: owner, title: "日程調整", description: "来週の予定") }
  let(:fixture) { Rails.root.join("spec/fixtures/files/image_position/wide.png") }

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
    project.project_image.attach(io: File.open(fixture), filename: "wide.png", content_type: "image/png")
    thread_record.list_background_image.attach(io: File.open(fixture), filename: "wide.png", content_type: "image/png")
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

    it "#{label}: プロジェクト詳細はカバーとタイトルを常に出し、スレッドの詳細・メンバーをボタンで開閉できる" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_path(project)

      expect(page).to have_css(".ba-project-head__cover img", visible: :visible)
      expect(page).to have_css("h1", text: "サイト制作")
      expect(page).to have_no_text("デザインの相談をする場所です。")
      expect(page).to have_css(".ba-thread-list__thumb img", count: 1)
      expect(page).to have_css("#project-members-title", text: /メンバー\s*2人/)
      expect(page).to have_no_css("#project-member-list", visible: :visible)
      expect(horizontal_overflow).to be <= 0
      shot("nakama_project_collapsed_#{key}")

      row = find(".ba-thread-list__item", text: "とても長いタイトル")
      button = row.find("button[data-ba-disclosure]")
      button.click
      expect(button["aria-expanded"]).to eq "true"
      expect(row).to have_text("デザインの相談をする場所です。")
      expect(row).to have_text("作成：わたし")
      expect(page).to have_current_path(business_project_path(project))
      # ほかの項目は閉じたまま。
      expect(page).to have_no_text("来週の予定")

      members_button = find("#members button[data-ba-disclosure]")
      members_button.click
      expect(page).to have_css("#project-member-list .ba-person__name", count: 2, visible: :visible)
      expect(horizontal_overflow).to be <= 0
      shot("nakama_project_expanded_#{key}")

      members_button.click
      expect(page).to have_no_css("#project-member-list", visible: :visible)
      button.click
      expect(row).to have_no_text("デザインの相談をする場所です。")

      # タイトルを押すとスレッドへ移動する。
      row.find("a.ba-thread-list__link").click
      expect(page).to have_current_path(business_project_thread_path(project, thread_record))
    end

    it "#{label}: 詳細ボタンはキーボード(Enter / Space)でも開閉できる" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_threads_path(project)

      button = find(".ba-thread-list__item", text: "日程調整").find("button[data-ba-disclosure]")
      button.send_keys(:enter)
      expect(button["aria-expanded"]).to eq "true"
      expect(page).to have_text("来週の予定")
      button.send_keys(:space)
      expect(button["aria-expanded"]).to eq "false"
      expect(page).to have_no_text("来週の予定")
      expect(horizontal_overflow).to be <= 0
      shot("nakama_thread_index_#{key}")
    end

    it "#{label}: スレッド詳細はイメージ画像を出し、「スレッド一覧へ」は会話カードの外の最下部にあり押せる" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      expect(page).to have_css(".ba-thread-header__image img", visible: :visible)
      expect(page).to have_no_css(".ba-conversation .ba-thread-back")
      expect(page).to have_css(".ba-conversation ~ .ba-thread-back .ba-btn--primary", text: "スレッド一覧へ")
      expect(page).to have_css(".ba-breadcrumb a", text: "スレッド一覧")
      expect(tappable?(".ba-thread-back__link")).to be true
      expect(horizontal_overflow).to be <= 0
      shot("nakama_thread_show_#{key}")
    end

    it "#{label}: 編集画面でイメージ画像を変更・削除でき、未設定に戻ると画像枠を出さない" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit edit_business_project_thread_path(project, thread_record)

      expect(page).to have_text("イメージ画像")
      expect(page).to have_no_text("背景画像を削除する")
      attach_file "project_thread_list_background_image_input", Rails.root.join("spec/fixtures/files/image_position/tall.png").to_s
      expect(page).to have_css("[data-image-position-field]:has(#project_thread_list_background_image_input) [data-image-position-editor]:not([hidden])")
      expect(horizontal_overflow).to be <= 0
      shot("nakama_thread_edit_image_#{key}")
      click_button "更新する"
      expect(page).to have_current_path(business_project_thread_path(project, thread_record))
      expect(thread_record.reload.list_background_image.filename.to_s).to eq "tall.png"

      visit edit_business_project_thread_path(project, thread_record)
      check "project_thread_remove_list_background_image"
      click_button "更新する"
      expect(page).to have_current_path(business_project_thread_path(project, thread_record))
      expect(page).to have_no_css(".ba-thread-header__image")
    end
  end
end
