require "rails_helper"
require "cgi"

# 招待用URLを未ログインで開いた人が、新規登録 → 確認メール → オンボーディングを実ブラウザで通し、招待先の詳細画面に着くこと。
# 確認メールのリンクは、Cookie を消した状態(別のブラウザ・アプリで開いた想定)で開く。データはすべて架空。
RSpec.describe "Business 招待用URLからの新規登録(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business", onboarding_done: true, name: "招待した人") }
  let(:community) do
    create(:community, owner: owner, domain: business_domain, name: "地域企画ラボ", join_approval_mode: :auto,
                       introduction: "地域の企画が好きな人が集まるコミュニティです。")
  end
  let(:project) { Project.create!(community: community, customer: owner, title: "商店街の魅力発信", description: "取材記事をつくります。") }

  before { CommunityCustomer.create!(community: community, customer: owner) }

  def sign_up_from_invite(invite_path, email)
    visit invite_path
    expect(page).to have_current_path(new_business_customer_session_path, wait: 10)
    click_link "新規登録はこちら"
    fill_in_sign_up_form(email)
    expect(page).to have_current_path(new_business_customer_session_path, wait: 10)

    Customer.find_by!(email: email)
  end

  # 登録画面は NAKAMA の表記で入力し、登録後の案内(ログイン画面)も NAKAMA の表記であること。
  def fill_in_sign_up_form(email)
    expect(page).to have_css(".domain-auth__logo", text: "NAKAMA")
    expect(page).to have_title("新規登録｜NAKAMA")
    ActionMailer::Base.deliveries.clear
    fill_in "customer_name", with: "招待された人"
    fill_in "customer_email", with: email
    fill_in "customer_password", with: "password"
    fill_in "customer_password_confirmation", with: "password"
    click_button "登録する"
    expect(page).to have_content("本人確認用のメールを送信しました", wait: 10)
    expect(page).to have_css(".domain-auth__logo", text: "NAKAMA")
    expect(page).not_to have_content("BeMyStyle")
  end

  # 届いた確認メール(NAKAMA 向け)のリンクを、別のブラウザで開いた想定(Cookie を持たない)。
  def confirm_in_other_browser(customer)
    mail = ActionMailer::Base.deliveries.find { |m| m.to == [customer.email] }
    expect(mail.subject).to eq "【NAKAMA】メールアドレスの確認"
    expect(mail[:from].display_names).to eq ["NAKAMA運営事務局"]
    expect(mail.body.decoded).not_to include("BeMyStyle", "音楽")
    Capybara.reset_session!
    visit devise_mail_link_url(mail)
    expect(page).to have_current_path(onboarding_step1_path, wait: 10)
    expect(page).to have_content("NAKAMAへようこそ。")
    expect(page).to have_title("はじめに｜NAKAMA")
  end

  def devise_mail_link_url(mail)
    href = CGI.unescapeHTML(mail.body.decoded.match(/href="([^"]+)"/)[1])
    uri = URI.parse(href)
    expect(uri.path).to eq business_customer_confirmation_path
    [uri.path, uri.query].join("?")
  end

  def shot(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  # 招待から登録した人のオンボーディングは2ステップ(コミュニティを探して参加するステップ・おすすめの一覧は無い)。
  def finish_onboarding(_customer, screenshot: nil)
    expect(page).to have_css(".step-label", text: "STEP 1 / 2")
    shot("#{screenshot}_step1") if screenshot
    click_link "スタートする"
    expect(page).to have_current_path(onboarding_step3_path, wait: 10)
    expect(page).to have_css(".step-label", text: "STEP 2 / 2")
    expect(page).to have_no_css(".community-list")
    expect(horizontal_overflow).to be <= 0
    shot("#{screenshot}_step2") if screenshot
    # ブラウザの「戻る」は1ステップ目に戻る(省いたステップは履歴に残らない)。
    page.go_back
    expect(page).to have_current_path(onboarding_step1_path, wait: 10)
    page.go_forward
    expect(page).to have_current_path(onboarding_step3_path, wait: 10)
    click_link "招待先へ進む"
  end

  { "スマホ" => [:mobile, -> { use_mobile_viewport }], "PC" => [:desktop, -> { use_desktop_viewport }] }.each do |label, (viewport_key, viewport)|
    it "#{label}: コミュニティの招待用URLから登録すると、オンボーディング完了後にコミュニティの詳細画面に着く" do
      visit new_business_customer_session_path
      instance_exec(&viewport)

      newcomer = sign_up_from_invite(business_community_path(community), "invited-community-#{viewport_key}@example.com")
      confirm_in_other_browser(newcomer)
      finish_onboarding(newcomer, screenshot: "invited_onboarding_#{viewport_key}")

      expect(page).to have_current_path(business_community_path(community), wait: 10)
      expect(page).to have_css("h1", text: "地域企画ラボ")
      expect(page).to have_link("参加する")
      expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be false
    end
  end

  it "プロジェクトの招待用URLから登録すると、オンボーディングではコミュニティを選ばず、完了後の参加案内から参加してプロジェクトに着く" do
    community.update!(join_approval_mode: :auto)
    visit new_business_customer_session_path
    use_mobile_viewport

    newcomer = sign_up_from_invite(business_project_path(project), "invited-project@example.com")
    confirm_in_other_browser(newcomer)
    finish_onboarding(newcomer)

    expect(page).to have_current_path(business_community_path(community), wait: 10)
    click_link "参加する"
    expect(page).to have_current_path(business_project_path(project), wait: 10)
    expect(page).to have_css("h1", text: "商店街の魅力発信")

    # 次回の通常ログインでは招待先へ転送しない。
    Capybara.reset_session!
    visit new_business_customer_session_path
    fill_in "customer_email", with: newcomer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def log_in(customer)
    Capybara.reset_session!
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
  end

  # 親コミュニティに参加しないままオンボーディングを終え、コミュニティの参加案内に着くまで。
  def arrive_at_community_guidance(email)
    newcomer = sign_up_from_invite(business_project_path(project), email)
    confirm_in_other_browser(newcomer)
    finish_onboarding(newcomer)

    expect(page).to have_current_path(business_community_path(community), wait: 10)
    expect(page).to have_text("招待されたプロジェクト「商店街の魅力発信」を開くには、先にこのコミュニティへの参加が必要です")
    newcomer
  end

  it "親コミュニティ未参加(自動承認): 参加案内から参加すると、元の招待プロジェクトへ進み、次回ログインでは転送しない" do
    visit new_business_customer_session_path
    use_mobile_viewport

    newcomer = arrive_at_community_guidance("guidance-auto@example.com")
    within("#community-join") { click_link "参加する" }

    expect(page).to have_current_path(business_project_path(project), wait: 10)
    expect(page).to have_css("h1", text: "商店街の魅力発信")
    expect(page).to have_text("コミュニティに参加しました")

    log_in(newcomer)
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  it "親コミュニティ未参加(承認制): 申請 → 運営者の承認 → ログインで元の招待プロジェクトへ進み、その後のログインでは転送しない" do
    community.update!(join_approval_mode: :manual)
    visit new_business_customer_session_path
    use_desktop_viewport

    newcomer = arrive_at_community_guidance("guidance-manual@example.com")
    within("#community-join") { click_link "参加を申請する" }
    expect(page).to have_text("コミュニティへ参加申請しました", wait: 10)
    expect(page).to have_current_path(business_community_path(community))

    # 承認前のログインでは転送しない。
    log_in(newcomer)
    expect(page).to have_current_path(business_root_path, wait: 10)

    # 運営者がメンバー管理画面で承認する(既存の承認フロー)。
    log_in(owner)
    expect(page).to have_current_path(business_root_path, wait: 10)
    visit business_permits_path(community)
    within(".ba-row", text: "招待された人") { click_link "承認" }
    expect(page).to have_text("コミュニティへ参加を許可しました", wait: 10)

    log_in(newcomer)
    expect(page).to have_current_path(business_project_path(project), wait: 10)
    expect(page).to have_css("h1", text: "商店街の魅力発信")

    log_in(newcomer)
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  { "スマホ" => [:mobile, -> { use_mobile_viewport }], "PC" => [:desktop, -> { use_desktop_viewport }] }.each do |label, (viewport_key, viewport)|
    it "#{label}: 招待用URLを経由しない新規登録は、確認メールを別のブラウザで開いても確認後に Business ホームへ進む" do
      visit new_business_customer_session_path
      instance_exec(&viewport)
      click_link "新規登録はこちら"
      fill_in_sign_up_form("plain-#{viewport_key}@example.com")

      newcomer = Customer.find_by!(email: "plain-#{viewport_key}@example.com")
      expect(newcomer.business_signup_invitation).to be_nil
      mail = ActionMailer::Base.deliveries.find { |m| m.to == [newcomer.email] }
      Capybara.reset_session!
      visit devise_mail_link_url(mail)
      expect(page).to have_current_path(business_root_path, wait: 10)
    end

    it "#{label}: プライベートプロジェクトの招待リンクから登録すると、確認メールを別のブラウザで開いても参加が成立してプロジェクトに着く" do
      secret = Project.create!(community: community, customer: owner, title: "非公開の取材チーム", description: "招待した人だけ", visibility: :private)
      _link, token = ProjectInvitationLink.issue!(project: secret, created_by: owner, expiry_days: 7)

      visit new_business_customer_session_path
      instance_exec(&viewport)
      visit business_project_invitation_path(token: token)
      click_link "新規登録して参加する"
      fill_in_sign_up_form("private-#{viewport_key}@example.com")

      newcomer = Customer.find_by!(email: "private-#{viewport_key}@example.com")
      confirm_in_other_browser(newcomer)
      finish_onboarding(newcomer)

      expect(page).to have_current_path(business_project_path(secret), wait: 10)
      expect(page).to have_content("非公開の取材チーム")
      expect(newcomer.reload.business_project_participant?(secret)).to be true
      expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be false
    end
  end
end
