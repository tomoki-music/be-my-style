require "rails_helper"

# 招待(招待用URL・プライベートプロジェクトの招待リンク)を引き継いで新規登録した NAKAMA の会員のオンボーディング。
# コミュニティを探して参加するステップ(と、ほかのコミュニティを勧める一覧)を省いて2ステップにし、完了後は招待先へ案内する。
# 招待を経由しない登録・音楽側のオンボーディングは従来どおり3ステップ。
RSpec.describe "Business 招待から登録した人のオンボーディング", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }
  let(:owner) { create(:customer, domain_name: "business", name: "運営者", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "招待元コミュニティ") }
  let!(:other_community) { create(:community, owner: owner, domain: business_domain, name: "おすすめされる別コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "招待テスト企画", description: "説明") }
  let(:secret) { Project.create!(community: community, customer: owner, title: "ひみつの企画", description: "非公開", visibility: :private) }

  before { CommunityCustomer.create!(community: community, customer: owner) }

  def register(email)
    post business_customer_registration_path, params: {
      customer: { email: email, password: "password", password_confirmation: "password", name: "新しい人" }
    }
    expect(response).to redirect_to(new_business_customer_session_path)
    Customer.find_by!(email: email)
  end

  def page(client = self)
    Nokogiri::HTML(client.response.body)
  end

  def step_label(client = self)
    page(client).at_css(".step-label").text.squish
  end

  def progress_width(client = self)
    page(client).at_css(".progress-bar")["style"]
  end

  def redirected_path(client)
    expect(client.response).to have_http_status(:found)
    URI.parse(client.response.location).path
  end

  def invite_via_community_url
    get business_community_path(community)
    newcomer = register("community-#{SecureRandom.hex(4)}@example.com")
    get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
    expect(response).to redirect_to(onboarding_step1_path)
    newcomer
  end

  def open_private_link(token)
    get business_project_invitation_path(token: token)
    follow_redirect!
  end

  # 招待から登録した人の画面: 2ステップで、コミュニティを探すステップ・おすすめの一覧を出さない。
  def expect_invited_flow(client = self)
    client.get onboarding_step1_path
    expect(step_label(client)).to eq "STEP 1 / 2"
    expect(progress_width(client)).to include("width: 50%")
    expect(page(client).text).to include("招待されたコミュニティ・プロジェクトへご案内します")
    expect(page(client).css("a").map { |a| a["href"] }).to include(onboarding_step3_path)
    expect(page(client).css("a").map { |a| a["href"] }).not_to include(onboarding_step2_path)

    client.get onboarding_step2_path
    expect(redirected_path(client)).to eq onboarding_step3_path

    client.get onboarding_step3_path
    expect(step_label(client)).to eq "STEP 2 / 2"
    expect(progress_width(client)).to include("width: 100%")
    expect(page(client).at_css(".community-list")).to be_nil
    expect(client.response.body).not_to include("おすすめされる別コミュニティ")
    expect(page(client).css("a").map(&:text)).to include("招待先へ進む")
  end

  def expect_normal_flow(client = self, listed_community: "おすすめされる別コミュニティ")
    client.get onboarding_step1_path
    expect(step_label(client)).to eq "STEP 1 / 3"
    expect(progress_width(client)).to include("width: 33%")
    expect(page(client).css("a").map { |a| a["href"] }).to include(onboarding_step2_path)

    client.get onboarding_step2_path
    expect(client.response).to have_http_status(:ok)
    expect(step_label(client)).to eq "STEP 2 / 3"
    expect(page(client).at_css(".community-list")).to be_present
    expect(page(client).at_css(".community-list").text).to include(listed_community) if listed_community

    client.get onboarding_step3_path
    expect(step_label(client)).to eq "STEP 3 / 3"
    expect(progress_width(client)).to include("width: 99%")
    expect(page(client).css("a").map(&:text)).to include("準備完了！")
  end

  describe "コミュニティの招待用URL" do
    it "コミュニティ探索を省き、完了後は招待先の詳細(参加案内)へ進む。自動参加はしない" do
      newcomer = invite_via_community_url
      expect_invited_flow

      patch onboarding_complete_path
      expect(response).to redirect_to(business_community_path(community))
      expect(Permit.exists?(customer: newcomer)).to be false
      expect(CommunityCustomer.exists?(customer: newcomer)).to be false
      expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be false
    end

    it "確認メールを別のブラウザで開いても、同じく省略した流れになる" do
      get business_community_path(community)
      register("other-browser@example.com")
      other_browser = open_session
      other_browser.get devise_mail_link_path
      expect(redirected_path(other_browser)).to eq onboarding_step1_path

      expect_invited_flow(other_browser)
      other_browser.patch onboarding_complete_path
      expect(redirected_path(other_browser)).to eq business_community_path(community)
    end

    it "完了後に戻る操作で開いても、再び招待先へ転送しない(通常のオンボーディングの表示に戻る)" do
      invite_via_community_url
      patch onboarding_complete_path
      expect(response).to redirect_to(business_community_path(community))

      get onboarding_step1_path
      expect(step_label).to eq "STEP 1 / 3"
      patch onboarding_complete_path
      expect(response).to redirect_to(business_root_path)
    end
  end

  describe "通常公開・限定公開のプロジェクトの招待用URL" do
    %i[listed unlisted].each do |visibility|
      it "#{visibility}: 親コミュニティ未参加なら、完了後にコミュニティの参加案内へ進み、招待先は参加成立まで残す" do
        project.update!(visibility: visibility)
        get business_project_path(project)
        newcomer = register("project-#{visibility}@example.com")
        get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
        expect_invited_flow

        patch onboarding_complete_path
        expect(response).to redirect_to(business_community_path(community))
        expect(flash[:notice]).to include("招待されたプロジェクト「招待テスト企画」を開くには")
        expect(BusinessSignupInvitation.find_by(customer_id: newcomer.id)).to have_attributes(target_type: "Project", target_id: project.id)
      end
    end
  end

  describe "プライベートプロジェクトの招待リンク" do
    it "コミュニティ探索を省き、完了時に招待を受け入れてプロジェクトへ進む。親コミュニティには参加しない" do
      _link, token = ProjectInvitationLink.issue!(project: secret, created_by: owner)
      open_private_link(token)
      newcomer = register("private@example.com")
      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      expect_invited_flow

      patch onboarding_complete_path
      expect(response).to redirect_to(business_project_path(secret))
      expect(newcomer.reload.business_project_participant?(secret)).to be true
      expect(newcomer.business_community_member?(community)).to be false
    end
  end

  describe "有効でない招待は、通常のオンボーディングにする(完了時の案内は従来どおり)" do
    it "期限切れ" do
      get business_community_path(community)
      newcomer = register("expired@example.com")
      newcomer.confirm
      sign_in newcomer
      travel_to((BusinessSignupInvitation::TTL + 1.hour).from_now) do
        expect_normal_flow
        patch onboarding_complete_path
        expect(response).to redirect_to(business_root_path)
        expect(flash[:alert]).to include("有効期限が切れています")
      end
    end

    it "招待先の削除" do
      newcomer = invite_via_community_url
      community.destroy!
      expect_normal_flow
      expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be true
      patch onboarding_complete_path
      expect(response).to redirect_to(business_root_path)
    end

    it "招待先のコミュニティでのアクセス停止" do
      newcomer = invite_via_community_url
      CommunityAccessSuspension.create!(community: community, customer: newcomer, suspended_by: owner)
      expect_normal_flow
    end

    it "プライベートの招待リンクの無効化" do
      _link, token = ProjectInvitationLink.issue!(project: secret, created_by: owner)
      open_private_link(token)
      newcomer = register("revoked@example.com")
      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      ProjectInvitationLink.revoke_all!(secret)

      expect_normal_flow
      patch onboarding_complete_path
      expect(response).to redirect_to(business_root_path)
      expect(flash[:alert]).to include("招待リンクが無効になっているため")
      expect(newcomer.reload.project_members).to be_empty
    end

    it "プライベートプロジェクトでのアクセス停止" do
      _link, token = ProjectInvitationLink.issue!(project: secret, created_by: owner)
      open_private_link(token)
      newcomer = register("project-suspended@example.com")
      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      ProjectAccessSuspension.create!(project: secret, customer: newcomer, suspended_by_id: owner.id)

      expect_normal_flow
    end
  end

  describe "従来どおりのもの" do
    it "招待を経由しない NAKAMA の新規登録は3ステップで、コミュニティを探して参加できる" do
      newcomer = register("plain@example.com")
      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      expect_normal_flow
      patch onboarding_complete_path
      expect(response).to redirect_to(business_root_path)
    end

    it "音楽側のオンボーディングは3ステップのまま" do
      music_user = create(:customer, domain_name: "music", onboarding_done: false)
      sign_in music_user
      expect_normal_flow(listed_community: nil) # 一覧は音楽側のコミュニティ
    end
  end
end
