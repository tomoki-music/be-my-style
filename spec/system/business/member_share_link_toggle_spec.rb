require "rails_helper"

# 招待用URLのメンバーへの表示設定を、スマホ幅・PC 幅の実ブラウザで確認する。データはすべて架空。
RSpec.describe "Business 招待用URLのメンバーへの表示設定(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business", name: "オーナー", onboarding_done: true) }
  let(:member) { create(:customer, domain_name: "business", name: "参加者", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "設定テスト") }
  let(:project) { Project.create!(community: community, customer: owner, title: "設定テスト企画", description: "説明") }

  before do
    [owner, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    ProjectMember.find_or_create_by!(project: project, customer: member)
  end

  def sign_in_as(customer)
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

    it "#{label}: オーナーが編集画面で OFF にすると、メンバーの詳細画面から招待用URLが消え、オーナーには案内付きで残る" do
      sign_in_as(owner)
      instance_exec(&viewport)
      visit edit_business_project_path(project)

      checkbox = find("#project_member_share_link_enabled", visible: :all)
      expect(checkbox).to be_checked
      page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", checkbox)
      expect(page).to have_text("アドレスバーや以前に送ったリンク")
      expect(horizontal_overflow).to be <= 0
      shot("member_share_link_field_#{key}")
      page.execute_script("arguments[0].click()", checkbox)
      page.execute_script("arguments[0].click()", find("input[type=submit][value='保存する'], input[type=submit][value='更新する']", match: :first))
      expect(page).to have_current_path(business_project_path(project), wait: 10)
      expect(project.reload.member_share_link_enabled).to be false

      expect(page).to have_css(".ba-share", text: "いまは一般のメンバーには表示していません")
      expect(horizontal_overflow).to be <= 0
      shot("member_share_link_owner_off_#{key}")

      Capybara.reset_session!
      sign_in_as(member)
      instance_exec(&viewport)
      visit business_project_path(project)
      expect(page).to have_css("h1", text: "設定テスト企画")
      expect(page).to have_no_css(".ba-share")
      expect(horizontal_overflow).to be <= 0
    end
  end
end
