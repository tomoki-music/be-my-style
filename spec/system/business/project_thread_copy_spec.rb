require "rails_helper"

# スレッドの「コピーして作成」を、スマホ幅と PC 幅の実ブラウザで確かめる。データはすべて架空。
RSpec.describe "Business スレッドのコピーして作成(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", thread_creation_policy: :all_members) }
  let(:fixture) { Rails.root.join("spec/fixtures/files/image_position/wide.png") }
  let!(:source) do
    ProjectThread.create!(project: project, customer: owner, title: "デザイン相談", description: "配色とレイアウトの相談",
                          list_color: "mint", list_icon: "palette").tap do |thread|
      thread.list_background_image.attach(io: File.open(fixture), filename: "wide.png", content_type: "image/png")
      thread.update!(list_background_image_position_x: 30, list_background_image_position_y: 60)
    end
  end

  before do
    [owner, me].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    ProjectMember.create!(project: project, customer: me)
    ProjectChat.create!(project: project, project_thread: source, customer: owner, body: "元スレッドだけの会話")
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

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    key = label == "スマホ" ? "sp" : "pc"

    it "#{label}: 管理操作から元の内容入りのフォームを開き、変更して作成すると新しいスレッドへ移動する" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit business_project_thread_path(project, source)

      expect(horizontal_overflow).to be <= 0
      shot("nakama_thread_copy_button_#{key}")
      click_link "コピーして作成"

      expect(page).to have_css("h1", text: "コピーして新しいスレッドを作成")
      expect(page).to have_field("project_thread[title]", with: "デザイン相談（コピー）")
      expect(page).to have_field("project_thread[description]", with: "配色とレイアウトの相談")
      expect(page).to have_checked_field("project_thread_list_color_mint", visible: :all)
      expect(page).to have_checked_field("project_thread_list_icon_palette", visible: :all)
      expect(page).to have_checked_field("copy_image")
      expect(page).to have_css("[data-image-position-editor]:not([hidden]) [data-image-position-image][style*='30% 60%']")
      expect(horizontal_overflow).to be <= 0
      shot("nakama_thread_copy_form_#{key}")

      fill_in "project_thread[title]", with: "デザイン相談 第2弾"
      fill_in "project_thread[description]", with: "第2弾で話すこと"
      expect { click_button "作成する"; expect(page).to have_text("スレッドを作成しました") }.to change(ProjectThread, :count).by(1)

      copied = ProjectThread.order(:id).last
      expect(page).to have_current_path(business_project_thread_path(project, copied))
      expect(page).to have_css("h1", text: "デザイン相談 第2弾")
      expect(page).to have_css(".ba-thread-header__image img", visible: :visible)
      expect(page).to have_text("作成：わたし")
      expect(page).to have_text("まだメッセージはありません")
      expect(page).to have_no_text("元スレッドだけの会話")
      expect(copied.list_background_image.blob_id).not_to eq source.list_background_image.blob_id
      expect(horizontal_overflow).to be <= 0
      shot("nakama_thread_copy_created_#{key}")
    end

    it "#{label}: キャンセルすると元のスレッドへ戻り、スレッドも画像データも作られない" do
      sign_in_via_business_form(me)
      instance_exec(&viewport)
      visit copy_business_project_thread_path(project, source)

      expect {
        click_link "キャンセル"
        expect(page).to have_current_path(business_project_thread_path(project, source))
      }.to change(ProjectThread, :count).by(0).and change(ActiveStorage::Blob, :count).by(0)
    end
  end

  it "作成できない設定の参加者にはボタンを出さない" do
    project.update!(thread_creation_policy: :owners_only)
    sign_in_via_business_form(me)
    use_mobile_viewport
    visit business_project_thread_path(project, source)

    expect(page).to have_css("h1", text: "デザイン相談")
    expect(page).to have_no_link("コピーして作成")
  end
end
