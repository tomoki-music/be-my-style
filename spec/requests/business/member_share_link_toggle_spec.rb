require "rails_helper"

# コミュニティ・プロジェクトの招待用URLを一般メンバーにも表示するかの設定(member_share_link_enabled)。
# 初期値は表示。OFF のときに表示する人と、設定を変更できる人は、どちらもシステム管理者と(親)コミュニティのオーナー本人だけ。
RSpec.describe "Business 招待用URLのメンバーへの表示設定", type: :request do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business", name: "オーナー", onboarding_done: true) }
  let(:admin) { create(:customer, domain_name: "business", name: "システム管理者", is_owner: :admin, onboarding_done: true) }
  let(:operator) { create(:customer, domain_name: "business", name: "運営者", onboarding_done: true) }
  let(:creator) { create(:customer, domain_name: "business", name: "作成者", onboarding_done: true) }
  let(:member) { create(:customer, domain_name: "business", name: "参加者", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "設定テスト") }
  let(:project) { Project.create!(community: community, customer: creator, title: "設定テスト企画", description: "説明") }

  before do
    [owner, operator, creator, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    CommunityOwner.find_or_create_by!(community: community, customer: operator)
    [creator, member].each { |customer| ProjectMember.find_or_create_by!(project: project, customer: customer) }
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  def share_visible?(path)
    get path
    doc.at_css(".ba-share [data-share-url]").present?
  end

  it "初期値は ON で、従来どおり詳細画面を見られる人全員に表示する" do
    expect(community.member_share_link_enabled).to be true
    expect(project.member_share_link_enabled).to be true
    [member, operator, creator, owner, admin].each do |customer|
      sign_in customer
      expect(share_visible?(business_community_path(community))).to be(true), "#{customer.name} のコミュニティ"
      expect(doc.text).not_to include("いまは一般のメンバーには表示していません")
      expect(share_visible?(business_project_path(project))).to be(true), "#{customer.name} のプロジェクト"
    end
  end

  it "OFF ではシステム管理者と(親)コミュニティのオーナー本人だけに、案内を添えて表示する(運営者・作成者には表示しない)" do
    community.update!(member_share_link_enabled: false)
    project.update!(member_share_link_enabled: false)

    { member => false, operator => false, creator => false, owner => true, admin => true }.each do |customer, shown|
      sign_in customer
      expect(share_visible?(business_community_path(community))).to eq(shown), "#{customer.name} のコミュニティ"
      expect(doc.text).to include("いまは一般のメンバーには表示していません（システム管理者とコミュニティのオーナーだけ") if shown
      expect(share_visible?(business_project_path(project))).to eq(shown), "#{customer.name} のプロジェクト"
      expect(doc.text).to include("いまは一般のメンバーには表示していません（システム管理者と親コミュニティのオーナーだけ") if shown
    end
  end

  it "プロジェクトの OFF は親コミュニティのオーナー本人が基準で、プロジェクト作成者がほかの人でも表示する" do
    project.update!(member_share_link_enabled: false)
    expect(project.customer).to eq(creator)
    sign_in owner
    expect(share_visible?(business_project_path(project))).to be true
  end

  it "コミュニティの設定はシステム管理者とオーナー本人だけが変えられる(運営者は変えられない)" do
    sign_in operator
    get edit_business_community_path(community)
    expect(doc.at_css("input[type=checkbox][name='community[member_share_link_enabled]']")).to be_nil
    expect(doc.text).to include("招待用URLのメンバーへの表示", "アドレスバーや以前に送ったリンク",
                               "システム管理者とコミュニティのオーナーにだけ表示します（運営者・プロジェクトを作成した人にも表示しません）")
    patch business_community_path(community), params: { community: { name: community.name, member_share_link_enabled: "0" } }
    expect(community.reload.member_share_link_enabled).to be true

    sign_in owner
    get edit_business_community_path(community)
    expect(doc.at_css("input[type=checkbox][name='community[member_share_link_enabled]']")).to be_present
    patch business_community_path(community), params: { community: { name: community.name, member_share_link_enabled: "0" } }
    expect(community.reload.member_share_link_enabled).to be false

    sign_in admin
    patch business_community_path(community), params: { community: { name: community.name, member_share_link_enabled: "1" } }
    expect(community.reload.member_share_link_enabled).to be true
  end

  it "プロジェクトの設定はシステム管理者と親コミュニティのオーナー本人だけが変えられる(運営者・作成者は変えられない)" do
    [operator, creator].each do |customer|
      sign_in customer
      get edit_business_project_path(project)
      expect(doc.at_css("input[type=checkbox][name='project[member_share_link_enabled]']")).to be_nil
      patch business_project_path(project), params: { project: { title: project.title, member_share_link_enabled: "0" } }
      expect(project.reload.member_share_link_enabled).to be true
    end

    sign_in owner
    get edit_business_project_path(project)
    expect(doc.at_css("input[type=checkbox][name='project[member_share_link_enabled]']")).to be_present
    patch business_project_path(project), params: { project: { title: project.title, member_share_link_enabled: "0" } }
    expect(project.reload.member_share_link_enabled).to be false

    sign_in admin
    patch business_project_path(project), params: { project: { title: project.title, member_share_link_enabled: "1" } }
    expect(project.reload.member_share_link_enabled).to be true
  end

  it "新規作成では設定を受け付けず、初期値(ON)にする" do
    sign_in owner
    post business_projects_path, params: { project: { community_id: community.id, title: "新しい企画", description: "説明", member_share_link_enabled: "0" } }
    expect(Project.find_by(title: "新しい企画")&.member_share_link_enabled).to be true
  end

  it "プライベートの招待リンクを発行できる人は変わらない(設定に関係なく、運営者・作成者には発行画面を出さず、オーナーには出す)" do
    [true, false].each do |enabled|
      project.update!(visibility: :private, member_share_link_enabled: enabled)
      [operator, creator].each do |customer|
        sign_in customer
        get business_project_invitation_link_path(project)
        expect(response).not_to have_http_status(:ok), "#{customer.name} enabled=#{enabled}"
      end
      sign_in owner
      get business_project_invitation_link_path(project)
      expect(response).to have_http_status(:ok), "オーナー enabled=#{enabled}"
    end
  end
end
