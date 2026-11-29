require "rails_helper"

# プライベート(招待制)プロジェクト。
#   - 一覧(ホーム・プロジェクト一覧・コミュニティ詳細)には、参加済みの本人にだけ「プライベート」のしるし付きで出す。
#     参加していない人(システム管理者・オーナーを含む)の一覧・通知には出さない。
#   - 詳細・スレッド・投稿・メンバー・添付は参加者と管理者だけ(それ以外は存在も分からない 404)。
#   - 参加は招待リンクからだけ(親コミュニティへの所属は求めない)。参加・参加申請のボタン/POST は受け付けない。
#   - 招待リンクの発行・無効化、プライベートへの変更・プライベートからの変更は、システム管理者と親コミュニティのオーナー本人だけ。
RSpec.describe "Business プライベートプロジェクト", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }
  let(:owner) { create(:customer, domain_name: "business", name: "オーナーさん", onboarding_done: true) }
  let(:co_manager) { create(:customer, domain_name: "business", name: "運営者さん", onboarding_done: true) }
  let(:admin) { create(:customer, domain_name: "business", name: "システム管理者", is_owner: :admin, onboarding_done: true) }
  let(:creator) { create(:customer, domain_name: "business", name: "作成者さん", onboarding_done: true) }
  let(:community_member) { create(:customer, domain_name: "business", name: "コミュニティ参加者さん", onboarding_done: true) }
  let(:invitee) { create(:customer, domain_name: "business", name: "招待された人", onboarding_done: true) }
  let(:community) do
    create(:community, owner: owner, domain: business_domain, name: "親コミュニティ", introduction: "紹介文", join_approval_mode: :manual)
  end
  let!(:secret) do
    Project.create!(community: community, customer: creator, title: "ひみつの企画", description: "内部の説明", visibility: :private)
  end
  let!(:listed) { Project.create!(community: community, customer: owner, title: "通常公開の企画", description: "誰でも探せます") }
  let!(:unlisted) do
    Project.create!(community: community, customer: owner, title: "限定公開の企画", description: "URLを知る人だけ", visibility: :unlisted)
  end

  before do
    [owner, co_manager, creator, community_member].each { |customer| CommunityCustomer.create!(community: community, customer: customer) }
    CommunityOwner.create!(community: community, customer: co_manager)
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  def issue_link(project_arg = nil, project: nil, by: owner, expiry_days: 7)
    project = project_arg || project || secret
    ProjectInvitationLink.issue!(project: project, created_by: by, expiry_days: expiry_days)
  end

  def general_thread(project = secret)
    project.project_threads.find_by!(general: true)
  end

  def open_link(client, token)
    client.get business_project_invitation_path(token: token)
    expect(client.response).to have_http_status(:found)
    # トークンはアドレスバー・履歴に残さず、トークンの無い受け入れ画面へ移る。
    expect(client.response.location).not_to include(token)
    expect(URI.parse(client.response.location).path).to eq business_project_invitation_path
    client.follow_redirect!
  end

  def redirected_path(client)
    expect(client.response).to have_http_status(:found)
    URI.parse(client.response.location).path
  end

  describe "招待なしの閲覧・参加の拒否" do
    it "コミュニティ参加者・コミュニティ外の人には、詳細・スレッド・メンバー・投稿・参加を存在しない場合と同じ 404 にする" do
      thread = general_thread
      [community_member, invitee].each do |customer|
        sign_in customer
        expect { get business_project_path(secret) }.to raise_error(ActiveRecord::RecordNotFound)
        sign_in customer
        expect { get business_project_threads_path(secret) }.to raise_error(ActiveRecord::RecordNotFound)
        sign_in customer
        expect { get business_project_thread_path(secret, thread) }.to raise_error(ActiveRecord::RecordNotFound)
        sign_in customer
        expect { get members_business_project_path(secret) }.to raise_error(ActiveRecord::RecordNotFound)
        sign_in customer
        expect {
          post business_project_thread_project_chats_path(secret, thread), params: { project_chat: { body: "のぞき見" } }
        }.to raise_error(ActiveRecord::RecordNotFound)
        sign_in customer
        expect { post join_business_project_path(secret) }.to raise_error(ActiveRecord::RecordNotFound)
      end

      expect(ProjectChat.where(project: secret)).to be_empty
      expect(secret.project_members).to be_empty
      expect(secret.project_join_requests).to be_empty
    end

    it "参加・参加申請の処理はプライベートを受け付けない(コミュニティ参加者でも)" do
      secret.update!(join_approval_mode: :auto)
      expect(Business::Memberships::JoinProject.call(project: secret, customer: community_member)).to eq :invite_only
      secret.update!(join_approval_mode: :manual)
      expect(Business::Memberships::JoinProject.call(project: secret, customer: community_member, message: "入れて")).to eq :invite_only
      expect(secret.project_members.count + secret.project_join_requests.count).to eq 0
    end

    it "添付ファイルは参加者以外には 404 にする" do
      ProjectMember.create!(project: secret, customer: invitee)
      chat = ProjectChat.create!(project: secret, customer: invitee, project_thread: general_thread, body: "資料です")
      chat.attachments.attach(io: File.open(Rails.root.join("spec/fixtures/files/business_chat/sample.pdf")), filename: "sample.pdf",
                              content_type: "application/pdf")
      attachment = chat.attachments.first

      sign_in community_member
      get business_chat_attachment_path(attachment)
      expect(response).to have_http_status(:not_found)

      sign_in invitee
      get business_chat_attachment_path(attachment)
      expect(response).to have_http_status(:found)
    end

    it "コミュニティの「プロジェクト管理」には、参加者・管理者に見えるときだけ「プライベート」のしるし付きで出す" do
      other_creator = create(:customer, domain_name: "business", onboarding_done: true)
      CommunityCustomer.create!(community: community, customer: other_creator)
      allow_any_instance_of(Customer).to receive(:can_create_project_for?).and_return(true)

      sign_in owner
      get business_community_project_management_path(community)
      row = doc.css(".ba-row").find { |node| node.text.include?("ひみつの企画") }
      expect(row.at_css(".ba-status--private").text.strip).to eq "プライベート"

      sign_in other_creator
      get business_community_project_management_path(community)
      expect(response.body).to include("通常公開の企画", "限定公開の企画")
      expect(response.body).not_to include("ひみつの企画")
    end

    it "管理権限のある人(作成者・運営者・オーナー・システム管理者)は招待なしで詳細を開ける" do
      [creator, co_manager, owner, admin].each do |customer|
        sign_in customer
        get business_project_path(secret)
        expect(response).to have_http_status(:ok)
        expect(doc.at_css("h1").text).to eq "ひみつの企画"
        expect(doc.at_css(".ba-status--private").text.strip).to eq "プライベート"
        # 詳細URLの招待用URLは出さない(このURLでは参加できない)。
        expect(doc.at_css("#share-project-#{secret.id}")).to be_nil
      end
    end
  end

  describe "一覧への表示(参加済みの本人だけ)" do
    # ホーム(TOP)・プロジェクト一覧・コミュニティ詳細の一覧カード。page: が無い一覧はそのままのページを読む。
    def card_for(title)
      doc.css(".ba-project-card").find { |node| node.at_css(".ba-project-card__title")&.text&.strip == title }
    end

    def listed_on(customer, path)
      sign_in customer
      get path
      expect(response).to have_http_status(:ok)
      card_for("ひみつの企画")
    end

    def pages
      { home: business_root_path, projects: business_projects_path, community: business_community_path(community) }
    end

    it "コミュニティにも参加している参加者には、3つの一覧すべてに「プライベート」のしるし付きで出す" do
      ProjectMember.create!(project: secret, customer: community_member)

      pages.each do |name, path|
        card = listed_on(community_member, path)
        expect(card).to be_present, "#{name} に出ていない"
        expect(card.at_css(".ba-status--private")&.text&.strip).to eq("プライベート"), "#{name} にしるしが無い"
        expect(card_for("通常公開の企画")&.at_css(".ba-status--private")).to be_nil if name != :home
      end
    end

    it "同じプロジェクトでも、参加していないコミュニティ参加者の一覧には出さない(件数にも数えない)" do
      ProjectMember.create!(project: secret, customer: community_member)
      other = create(:customer, domain_name: "business", onboarding_done: true)
      CommunityCustomer.create!(community: community, customer: other)
      ProjectMember.create!(project: listed, customer: other)

      pages.each do |name, path|
        expect(listed_on(other, path)).to be_nil, "#{name} に出ている"
        expect(response.body).not_to include("ひみつの企画")
      end
      sign_in other
      get business_community_path(community)
      expect(doc.at_css("#community-projects-title .ba-count").text).to eq "1件"
      sign_in community_member
      get business_community_path(community)
      expect(doc.at_css("#community-projects-title .ba-count").text).to eq "2件"
    end

    it "親コミュニティ未所属の招待メンバーには、ホームとプロジェクト一覧に出す(コミュニティ詳細の内部は見えないまま)" do
      ProjectMember.create!(project: secret, customer: invitee)

      expect(listed_on(invitee, business_root_path)&.at_css(".ba-status--private")).to be_present
      expect(listed_on(invitee, business_projects_path)&.at_css(".ba-status--private")).to be_present
      expect(response.body).not_to include("通常公開の企画", "限定公開の企画")

      sign_in invitee
      get business_community_path(community)
      expect(response.body).not_to include("ひみつの企画", "通常公開の企画")
      expect(doc.at_css("#projects")).to be_nil
    end

    it "参加していないシステム管理者・オーナー・運営者の一覧には出さず、プロジェクト管理と直接URLからは開ける" do
      [admin, owner, co_manager].each do |customer|
        pages.each do |name, path|
          expect(listed_on(customer, path)).to be_nil, "#{customer.name} の #{name} に出ている"
        end
        sign_in customer
        get business_community_project_management_path(community)
        expect(response.body).to include("ひみつの企画")
        sign_in customer
        get business_project_path(secret)
        expect(response).to have_http_status(:ok)
      end
    end

    it "参加している管理者(オーナー)には一覧にも出す" do
      ProjectMember.create!(project: secret, customer: owner)
      expect(listed_on(owner, business_root_path)).to be_present
      expect(listed_on(owner, business_projects_path)).to be_present
      expect(listed_on(owner, business_community_path(community))).to be_present
    end

    it "退出・プロジェクトのアクセス停止・親コミュニティのアクセス停止の後は一覧から消え、直接URLも 404 にする" do
      leave_by = {
        "退出" => ->(customer) { Business::Memberships::RevokeProjectAccess.call(project: secret, customer: customer) },
        "プロジェクトのアクセス停止" => lambda { |customer|
          Business::Memberships::RevokeProjectAccess.call(project: secret, customer: customer, suspend: true, actor: owner)
        },
        "親コミュニティのアクセス停止" => lambda { |customer|
          Business::Memberships::RevokeCommunityAccess.call(community: community, customer: customer, suspend: true, actor: owner)
        }
      }

      leave_by.each do |label, revoke|
        customer = create(:customer, domain_name: "business", onboarding_done: true)
        ProjectMember.create!(project: secret, customer: customer)
        expect(listed_on(customer, business_projects_path)).to be_present, "#{label} の前に出ていない"

        revoke.call(customer)

        expect(listed_on(customer, business_root_path)).to be_nil, "#{label} の後もホームに出ている"
        expect(listed_on(customer, business_projects_path)).to be_nil, "#{label} の後もプロジェクト一覧に出ている"
        sign_in customer
        expect { get business_project_path(secret) }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    it "参加の行が残っていても、アクセス停止の記録があれば出さない(古いデータ・処理の途中)" do
      ProjectMember.create!(project: secret, customer: invitee)
      ProjectAccessSuspension.create!(project: secret, customer: invitee, suspended_by: owner)
      expect(listed_on(invitee, business_projects_path)).to be_nil

      ProjectAccessSuspension.where(customer: invitee).delete_all
      CommunityAccessSuspension.create!(community: community, customer: invitee, suspended_by: owner)
      expect(listed_on(invitee, business_projects_path)).to be_nil
      expect(listed_on(invitee, business_root_path)).to be_nil
    end

    it "承認待ちの申請(プライベートでは本来作られない行)だけの人には出さない" do
      ProjectJoinRequest.create!(project: secret, customer: community_member)
      pages.each { |name, path| expect(listed_on(community_member, path)).to be_nil, "#{name} に出ている" }
    end

    it "通常公開・限定公開の一覧の扱いは変えない" do
      ProjectMember.create!(project: listed, customer: community_member)
      ProjectMember.create!(project: unlisted, customer: community_member)

      sign_in community_member
      get business_projects_path
      expect(card_for("通常公開の企画")).to be_present
      expect(card_for("限定公開の企画")).to be_nil
      get business_root_path
      expect(card_for("通常公開の企画")).to be_present
      expect(card_for("限定公開の企画")).to be_nil
      get business_community_path(community)
      expect(card_for("通常公開の企画")).to be_present
      expect(card_for("限定公開の企画")).to be_nil
      get business_project_path(unlisted)
      expect(response).to have_http_status(:ok)
    end
  end

  describe "通知・投稿の選択肢" do
    it "プライベートを作成しても、コミュニティ参加者へ作成通知を送らない" do
      allow_any_instance_of(Customer).to receive(:has_feature?).and_call_original
      allow_any_instance_of(Customer).to receive(:has_feature?).with(:business_project_create, community: community).and_return(true)
      sign_in owner
      expect {
        post business_projects_path, params: { project: { community_id: community.id, title: "新しいひみつ", description: "x", visibility: "private" } }
      }.not_to change { Notification.where(action: "project_created").count }
      expect(Project.find_by!(title: "新しいひみつ")).to be_visibility_private

      expect {
        post business_projects_path, params: { project: { community_id: community.id, title: "新しい公開", description: "x", visibility: "listed" } }
      }.to change { Notification.where(action: "project_created").count }
    end

    it "後からプライベートにしたプロジェクトの過去の通知は、参加者以外には一覧に出さず、未読数にも数えない" do
      community_member.business_notification_project_created(owner, listed)
      Business::Projects::ChangeVisibility.call(project: listed, visibility: "private")

      sign_in community_member
      get business_notifications_path
      expect(response.body).not_to include("通常公開の企画", "閲覧できな")
      expect(doc.css(".ba-notification")).to be_empty
      expect(doc.at_css("body")["data-nakama-app-badge"]).to eq "0"
      expect(Business::UnreadNotificationCount.call(community_member)).to eq 0
    end

    it "ビジネス投稿(ログイン中の全員が見られる)のプロジェクトの選択肢にプライベートを出さない" do
      ProjectMember.create!(project: secret, customer: community_member)
      ProjectMember.create!(project: listed, customer: community_member)
      sign_in community_member
      get new_business_post_path
      options = doc.css("select#post_project_id option").map(&:text)
      expect(options).to include("通常公開の企画")
      expect(options).not_to include("ひみつの企画")
    end

    describe "参加者への通知(本人の通知設定に従う)と、権限のない人への表示" do
      include ActiveJob::TestHelper

      let(:mail_off) { create(:customer, domain_name: "business", name: "メールオフさん", onboarding_done: true) }
      let(:in_app_off) { create(:customer, domain_name: "business", name: "画面内オフさん", onboarding_done: true) }

      before do
        ActionMailer::Base.deliveries.clear
        [invitee, mail_off, in_app_off].each { |customer| ProjectMember.create!(project: secret, customer: customer) }
        BusinessNotificationSetting.create!(customer: invitee, email_enabled: true, in_app_enabled: true)
        BusinessNotificationSetting.create!(customer: mail_off, email_enabled: false, in_app_enabled: true)
        BusinessNotificationSetting.create!(customer: in_app_off, email_enabled: true, in_app_enabled: false)
      end

      def post_to_secret(by:, body:)
        sign_in by
        perform_enqueued_jobs do
          post business_project_thread_project_chats_path(secret, general_thread), params: { project_chat: { body: body } }
        end
      end

      def mails_to(customer)
        ActionMailer::Base.deliveries.select { |mail| mail.to.include?(customer.email) }
      end

      it "スレッド投稿は、コミュニティ未参加の招待メンバーにも設定どおり届き、参加していない人には届かない" do
        post_to_secret(by: creator, body: "社外秘の進捗です")

        expect(Notification.find_by!(action: "project_message", visited: invitee)).to have_attributes(hidden_in_app: false)
        expect(Notification.find_by!(action: "project_message", visited: mail_off)).to have_attributes(hidden_in_app: false)
        expect(Notification.find_by!(action: "project_message", visited: in_app_off)).to have_attributes(hidden_in_app: true)
        expect(Notification.where(action: "project_message", visited: [community_member, owner, co_manager])).to be_empty

        expect(mails_to(invitee).size).to eq 1
        expect(mails_to(invitee).first.body.encoded).to include("社外秘の進捗です")
        expect(mails_to(in_app_off).size).to eq 1
        expect(mails_to(mail_off)).to be_empty
        expect(ActionMailer::Base.deliveries.flat_map(&:to)).not_to include(community_member.email)

        sign_in invitee
        get business_notifications_path
        expect(response.body).to include("ひみつの企画")
        sign_in in_app_off
        get business_notifications_path
        expect(response.body).not_to include("ひみつの企画")
      end

      it "招待リンクからの参加は、内部を閲覧できる人へ設定どおり通知し、コミュニティ参加者には知らせない" do
        _link, token = issue_link
        newcomer = create(:customer, domain_name: "business", onboarding_done: true)
        sign_in newcomer
        open_link(self, token)
        perform_enqueued_jobs { post accept_business_project_invitation_path }

        joined = Notification.where(action: "project_joined", visitor: newcomer)
        expect(joined.map(&:visited)).to include(owner, co_manager, invitee, mail_off, in_app_off)
        expect(joined.find_by!(visited: in_app_off).hidden_in_app).to be true
        expect(joined.where(visited: community_member)).to be_empty
        expect(mails_to(invitee).size).to eq 1
        expect(mails_to(mail_off)).to be_empty
        expect(mails_to(community_member)).to be_empty
      end

      it "閲覧できなくなった人には、通知一覧にその通知を出さない(プロジェクト名・本文・リンクも出ない)" do
        post_to_secret(by: creator, body: "社外秘の進捗です")
        Business::Memberships::RevokeProjectAccess.call(project: secret, customer: invitee, suspend: true, actor: owner)
        invitee.business_notification_project_joined(creator, secret)

        sign_in invitee
        get business_notifications_path
        expect(response.body).not_to include("ひみつの企画", "社外秘の進捗です", "親コミュニティ / ")
        expect(response.body).not_to include("閲覧できな")
        expect(doc.css(".ba-notification")).to be_empty
        expect(response.body).not_to include(business_project_path(secret))
      end

      it "メールは送信時に閲覧権限を確かめ直し、送信までに閲覧できなくなった人へは名前・URLを送らない" do
        joined_mail = CustomerMailer.with(ac_customer: creator, ps_customer: invitee, project: secret).business_project_joined_mail
        Business::Memberships::RevokeProjectAccess.call(project: secret, customer: invitee)
        expect { joined_mail.deliver_now }.not_to change(ActionMailer::Base.deliveries, :size)

        # 作成時は通常公開で、送信前にプライベートへ変わった場合(作成通知はコミュニティ参加者あて)。
        created_mail = CustomerMailer.with(ac_customer: owner, ps_customer: community_member, project: listed).business_project_created_mail
        Business::Projects::ChangeVisibility.call(project: listed, visibility: "private")
        expect { created_mail.deliver_now }.not_to change(ActionMailer::Base.deliveries, :size)

        # 閲覧できる参加者へは従来どおり送る。
        member_mail = CustomerMailer.with(ac_customer: creator, ps_customer: mail_off.tap { |c| c.business_notification_setting.update!(email_enabled: true) }, project: secret)
        expect { member_mail.business_project_joined_mail.deliver_now }.to change(ActionMailer::Base.deliveries, :size).by(1)
        expect(ActionMailer::Base.deliveries.last.body.encoded).to include("ひみつの企画")
      end
    end
  end

  describe "招待リンクの発行・無効化" do
    it "親コミュニティのオーナーは発行でき、リンクはその応答にだけ表示される(トークンは保存しない)" do
      sign_in owner
      get business_project_invitation_link_path(secret)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("招待リンクはまだ発行されていません")

      post business_project_invitation_link_path(secret), params: { expiry_days: "30" }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      url = doc.at_css("#invitation-link-url")["value"]
      token = Rack::Utils.parse_query(URI.parse(url).query).fetch("token")
      expect(token.length).to be >= 43

      link = secret.project_invitation_links.last!
      expect(link.token_digest).to eq ProjectInvitationLink.digest(token)
      expect(link.attributes.values.map(&:to_s)).not_to include(token)
      expect(link.expires_at).to be_within(1.minute).of(30.days.from_now)
      expect(link.created_by).to eq owner

      get business_project_invitation_link_path(secret)
      expect(response.body).not_to include(token)
      expect(doc.at_css(".ba-invite-link__facts").text).to include("有効", "0人")
    end

    it "選択肢にない期限は既定の7日にする" do
      sign_in owner
      post business_project_invitation_link_path(secret), params: { expiry_days: "365" }
      expect(secret.project_invitation_links.last!.expires_at).to be_within(1.minute).of(7.days.from_now)
    end

    it "再発行すると古いリンクは使えなくなり、無効化するとどのリンクも使えなくなる" do
      _old_link, old_token = issue_link
      sign_in owner
      post business_project_invitation_link_path(secret)
      new_token = Rack::Utils.parse_query(URI.parse(doc.at_css("#invitation-link-url")["value"]).query).fetch("token")
      expect(ProjectInvitationLink.find_by_token(old_token).status).to eq :revoked
      expect(ProjectInvitationLink.find_by_token(new_token).status).to eq :active

      delete business_project_invitation_link_path(secret)
      expect(response).to redirect_to(business_project_invitation_link_path(secret))
      expect(ProjectInvitationLink.find_by_token(new_token).status).to eq :revoked
    end

    it "システム管理者も発行できるが、運営者・プロジェクト作成者は発行・無効化できない" do
      sign_in admin
      post business_project_invitation_link_path(secret)
      expect(response).to have_http_status(:ok)

      [co_manager, creator].each do |customer|
        sign_in customer
        expect {
          post business_project_invitation_link_path(secret)
          delete business_project_invitation_link_path(secret)
        }.not_to(change { ProjectInvitationLink.order(:id).pluck(:id, :revoked_at) })
        expect(response).to redirect_to(business_project_path(secret))

        get business_project_path(secret)
        expect(doc.css(".ba-manage-bar a").map(&:text)).not_to include("招待リンク")
      end
    end

    it "プライベートでないプロジェクトでは発行できない" do
      sign_in owner
      post business_project_invitation_link_path(listed)
      expect(response).to redirect_to(edit_business_project_path(listed))
      expect(ProjectInvitationLink.count).to eq 0
    end

    it "トークンはログに出さない(リクエストのパスは :token を伏せた形で記録される)" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      expect(filter.filter("token" => "secret-token")).to eq("token" => "[FILTERED]")

      # Rails のリクエストログ("Started GET ...")は filtered_path を使う。アプリの設定(パラメータの伏せ字)を渡して確かめる。
      rack_request = Rack::MockRequest.env_for("/business/project_invitation?token=secret-token").merge(Rails.application.env_config)
      expect(ActionDispatch::Request.new(rack_request).filtered_path).to eq "/business/project_invitation?token=[FILTERED]"
    end
  end

  describe "有効な招待からの参加(ログイン済み)" do
    it "招待リンクを開いて「参加する」を押すと、親コミュニティに入らずにプロジェクトへ参加し、プロジェクトへ進む" do
      _link, token = issue_link
      sign_in invitee
      open_link(self, token)
      expect(response).to have_http_status(:ok)
      expect(doc.at_css("#invite-title").text).to eq "ひみつの企画"
      expect(response.body).to include("コミュニティ：親コミュニティ")
      expect(response.body).not_to include("内部の説明")
      # 開いただけでは参加しない。
      expect(invitee.business_project_participant?(secret)).to be false

      post accept_business_project_invitation_path
      expect(response).to redirect_to(business_project_path(secret))
      expect(invitee.business_project_participant?(secret)).to be true
      expect(invitee.business_community_member?(community)).to be false
      expect(secret.project_invitation_links.last!.used_count).to eq 1

      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(doc.at_css("#threads")).to be_present
      expect(doc.css("#members .ba-person__name").map(&:text)).to include("招待された人")

      # 親コミュニティの会話・ほかのプロジェクトは見えないまま。
      get business_community_path(community)
      expect(response.body).not_to include("限定公開の企画", "通常公開の企画")
      sign_in invitee
      expect { get business_project_path(Project.create!(community: community, customer: owner, title: "別のひみつ", visibility: :private)) }
        .to raise_error(ActiveRecord::RecordNotFound)
    end

    it "スレッドへ投稿でき、参加をメンバー(管理者)へ通知する" do
      _link, token = issue_link
      sign_in invitee
      open_link(self, token)
      expect { post accept_business_project_invitation_path }.to change { Notification.where(action: "project_joined", visited: owner).count }.by(1)

      post business_project_thread_project_chats_path(secret, general_thread), params: { project_chat: { body: "よろしくお願いします" } }
      expect(ProjectChat.where(project: secret, customer: invitee).pluck(:body)).to eq ["よろしくお願いします"]
    end

    it "同じリンクを複数人が使える。参加済みの人がもう一度開くとプロジェクトへ進むだけ" do
      _link, token = issue_link
      second = create(:customer, domain_name: "business", onboarding_done: true)
      [invitee, second].each do |customer|
        sign_in customer
        open_link(self, token)
        post accept_business_project_invitation_path
      end
      expect(secret.project_invitation_links.last!.used_count).to eq 2

      sign_in invitee
      get business_project_invitation_path(token: token)
      follow_redirect!
      expect(response).to redirect_to(business_project_path(secret))
      expect(secret.project_invitation_links.last!.used_count).to eq 2
    end

    it "アクセス停止中の人は参加できない" do
      _link, token = issue_link
      ProjectAccessSuspension.create!(project: secret, customer: invitee, suspended_by: owner)
      sign_in invitee
      open_link(self, token)
      expect(response.body).to include("アクセスが停止されているため、参加できません")
      post accept_business_project_invitation_path
      expect(invitee.business_project_participant?(secret)).to be false
    end

    it "未ログインで開くとログインを案内し、ログイン後に受け入れ画面へ戻る。参加後の通常ログインでは転送しない" do
      _link, token = issue_link
      open_link(self, token)
      expect(response.body).to include("ひみつの企画", "ログインして参加する", "新規登録して参加する")

      post business_customer_session_path, params: { customer: { email: invitee.email, password: "password" } }
      expect(response).to redirect_to(business_project_invitation_path)
      follow_redirect!
      expect(response.body).to include("参加する")
      post accept_business_project_invitation_path
      expect(response).to redirect_to(business_project_path(secret))

      delete destroy_customer_session_path
      post business_customer_session_path, params: { customer: { email: invitee.email, password: "password" } }
      expect(response).to redirect_to(business_root_path)
    end
  end

  describe "期限切れ・無効化・削除済みの招待" do
    it "期限切れ・無効化済み・存在しないリンクは案内を出し、参加させない(プロジェクト名は出さない)" do
      expired_link, expired_token = issue_link(expiry_days: 1)
      travel_to(2.days.from_now) do
        sign_in invitee
        open_link(self, expired_token)
        expect(response).to have_http_status(:gone)
        expect(response.body).to include("有効期限が切れています")
        expect(response.body).not_to include("ひみつの企画")
        post accept_business_project_invitation_path
        expect(response).to have_http_status(:not_found)
      end
      expect(expired_link.reload.used_count).to eq 0

      _link, token = issue_link
      ProjectInvitationLink.revoke_all!(secret)
      open_link(self, token)
      expect(response).to have_http_status(:gone)
      expect(response.body).to include("無効になっています")

      open_link(self, "not-a-real-token")
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("招待リンクが見つかりません")
      expect(invitee.business_project_participant?(secret)).to be false
    end

    it "受け入れ画面を開いた後に無効化されたら、「参加する」を押しても参加しない" do
      _link, token = issue_link
      sign_in invitee
      open_link(self, token)
      ProjectInvitationLink.revoke_all!(secret)
      post accept_business_project_invitation_path
      expect(response).to have_http_status(:gone)
      expect(invitee.business_project_participant?(secret)).to be false
    end

    it "プロジェクトが削除されたリンクは「見つかりません」と案内する" do
      _link, token = issue_link
      secret.destroy!
      open_link(self, token)
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("プロジェクトが削除された可能性があります")
    end

    it "トークン付きの URL では画面を描かず、有効・無効にかかわらずトークンの無い URL へ移す(Referer にトークンを付けない)" do
      _link, token = issue_link
      expired_link, expired_token = issue_link(project: Project.create!(community: community, customer: owner, title: "別", visibility: :private), expiry_days: 1)
      expired_link.update_columns(expires_at: 1.minute.ago)
      [token, expired_token, "not-a-real-token", ""].each do |value|
        get business_project_invitation_path(token: value)
        expect(response).to have_http_status(:found)
        expect(response.location).to eq business_project_invitation_url
        expect(response.headers["Referrer-Policy"]).to eq "no-referrer"
        expect(response.body).not_to include("<link", "<script")
      end
    end
  end

  describe "アカウント未作成の人(招待リンク → 新規登録 → 確認メール → オンボーディング)" do
    def register(email)
      post business_customer_registration_path, params: {
        customer: { email: email, password: "password", password_confirmation: "password", name: "新しい人" }
      }
      expect(response).to redirect_to(new_business_customer_session_path)
      Customer.find_by!(email: email)
    end

    def go_through_onboarding(client)
      client.get onboarding_step1_path
      client.get onboarding_step2_path
      client.get onboarding_step3_path
      client.patch onboarding_complete_path
    end

    it "確認メールを別のブラウザで開いても、オンボーディング完了時に参加が成立してプロジェクトへ進み、次のログインでは転送しない" do
      link, token = issue_link
      open_link(self, token)
      newcomer = register("private-invite@example.com")
      expect(newcomer.business_signup_invitation).to have_attributes(target_type: "Project", target_id: secret.id, project_invitation_link_id: link.id)

      # 届いたメールのリンク(NAKAMA の確認画面)をそのまま開く。
      other_browser = open_session
      confirmation_link = devise_mail_link_path
      expect(confirmation_link).to start_with("#{business_customer_confirmation_path}?")
      other_browser.get confirmation_link
      expect(redirected_path(other_browser)).to eq onboarding_step1_path
      go_through_onboarding(other_browser)
      expect(redirected_path(other_browser)).to eq business_project_path(secret)

      expect(newcomer.reload.business_project_participant?(secret)).to be true
      expect(newcomer.business_community_member?(community)).to be false
      expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be false
      expect(link.reload.used_count).to eq 1

      other_browser.follow_redirect!
      expect(other_browser.response).to have_http_status(:ok)
      expect(other_browser.response.body).to include("ひみつの企画")

      other_browser.delete destroy_customer_session_path
      other_browser.post business_customer_session_path, params: { customer: { email: newcomer.email, password: "password" } }
      expect(redirected_path(other_browser)).to eq business_root_path
    end

    it "期限内に登録を始めていれば、確認・オンボーディングが期限後でも参加できる" do
      link, token = issue_link(expiry_days: 1)
      newcomer = nil
      # 期限の直前に開いて登録し、期限の後に確認メール(有効期限は Devise の confirm_within = 1日)を開く。
      travel_to(23.hours.from_now) do
        open_link(self, token)
        newcomer = register("late-confirm@example.com")
      end

      travel_to(26.hours.from_now) do
        expect(link.reload.status).to eq :expired
        get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
        go_through_onboarding(self)
        expect(response).to redirect_to(business_project_path(secret))
        expect(newcomer.reload.business_project_participant?(secret)).to be true
      end
    end

    # 登録を始めた後(確認メール・オンボーディングの途中)に招待の状態が変わった場合。参加を確定する時点の最新の状態で判断し、
    # 古い招待では参加させない。期限の経過だけは、登録から最大7日(BusinessSignupInvitation::TTL)まで認める。
    {
      "リンクを無効化した" => ->(project) { ProjectInvitationLink.revoke_all!(project) },
      "リンクを再発行した(新しいリンクは有効)" => ->(project) { ProjectInvitationLink.issue!(project: project, created_by: project.community.owner) },
      "通常公開に変更した" => ->(project) { Business::Projects::ChangeVisibility.call(project: project, visibility: "listed") },
      "限定公開に変更した" => ->(project) { Business::Projects::ChangeVisibility.call(project: project, visibility: "unlisted") },
      "通常公開にしてからプライベートに戻した" => lambda { |project|
        Business::Projects::ChangeVisibility.call(project: project, visibility: "listed")
        Business::Projects::ChangeVisibility.call(project: project, visibility: "private")
      },
      "リンクの状態は変えずに、公開範囲の列だけ通常公開に変わった" => ->(project) { project.update_columns(visibility: Project.visibilities[:listed]) }
    }.each do |change, apply|
      it "登録後に#{change}場合は、オンボーディング完了時に参加させず、プロジェクト名を出さずに案内する" do
        _link, token = issue_link
        open_link(self, token)
        newcomer = register("changed-#{change.hash.abs}@example.com")
        apply.call(secret)

        get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
        go_through_onboarding(self)
        expect(response).to redirect_to(business_root_path)
        expect(flash[:alert]).to include("招待リンクが無効になっているため、プロジェクトに参加できませんでした")
        expect(flash[:alert]).not_to include("ひみつの企画")
        expect(newcomer.reload.project_members.where(project: secret)).to be_empty
        expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be false
      end
    end

    it "登録後にプロジェクトが削除された場合は、参加させずに案内する" do
      _link, token = issue_link
      open_link(self, token)
      newcomer = register("deleted-after-signup@example.com")
      secret.destroy!

      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      go_through_onboarding(self)
      expect(response).to redirect_to(business_root_path)
      expect(flash[:alert]).to be_present
      expect(flash[:alert]).not_to include("ひみつの企画")
      expect(ProjectMember.where(customer: newcomer)).to be_empty
      expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be false
    end

    it "登録後に親コミュニティでアクセス停止になった場合は、参加させない" do
      _link, token = issue_link
      open_link(self, token)
      newcomer = register("suspended-after-signup@example.com")
      CommunityAccessSuspension.create!(community: community, customer: newcomer, suspended_by: owner)

      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      go_through_onboarding(self)
      expect(response).to redirect_to(business_root_path)
      expect(newcomer.reload.project_members.where(project: secret)).to be_empty
    end

    it "オンボーディングを投稿で終えた場合・ログイン時に残りを処理する場合も、最新の状態で判断する" do
      _link, token = issue_link
      open_link(self, token)
      newcomer = register("post-path@example.com")
      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      ProjectInvitationLink.revoke_all!(secret)

      get onboarding_step3_path
      post business_posts_path, params: { post: { title: "はじめまして", body: "よろしく", tag_list: "", category: Post.categories.keys.first } }
      expect(flash[:alert]).to include("招待リンクが無効になっているため")
      expect(newcomer.reload.project_members.where(project: secret)).to be_empty

      # ログイン時(SignupInvitations::Resume)に残っていた招待も、同じ判定を通す。
      other = create(:customer, domain_name: "business", onboarding_done: true)
      link, = issue_link
      BusinessSignupInvitation.create!(customer: other, target_type: "Project", target_id: secret.id, project_invitation_link: link, expires_at: 7.days.from_now)
      ProjectInvitationLink.revoke_all!(secret)
      expect(Business::SignupInvitations::Resume.call(other)).to be_nil
      expect(other.reload.project_members.where(project: secret)).to be_empty
      expect(BusinessSignupInvitation.exists?(customer_id: other.id)).to be false
    end

    it "参加確定の処理は、ロックの中でリンクとプロジェクトを読み直して判定する(画面を開いた後の変更も反映する)" do
      link, = issue_link
      stale_link = ProjectInvitationLink.find(link.id)
      ProjectInvitationLink.revoke_all!(secret)
      expect(stale_link.revoked_at).to be_nil # 読み込んだ時点では有効に見える
      expect(Business::Memberships::AcceptProjectInvitation.call(link: stale_link, customer: invitee, check_expiry: false)).to eq :invalid

      fresh_link, = issue_link
      stale = ProjectInvitationLink.find(fresh_link.id)
      Project.where(id: secret.id).update_all(visibility: Project.visibilities[:listed])
      expect(Business::Memberships::AcceptProjectInvitation.call(link: stale, customer: invitee, check_expiry: false)).to eq :invalid
      expect(invitee.project_members.where(project: secret)).to be_empty
    end

    it "登録から7日(招待の記録の期限)を過ぎたら、リンクが有効でも参加させない" do
      _link, token = issue_link(expiry_days: 30)
      open_link(self, token)
      newcomer = register("over-ttl@example.com")
      newcomer.business_signup_invitation.update!(expires_at: 1.minute.ago)
      newcomer.update!(confirmed_at: Time.current)

      sign_in newcomer
      go_through_onboarding(self)
      expect(response).to redirect_to(business_root_path)
      expect(newcomer.reload.project_members.where(project: secret)).to be_empty
    end

    it "プライベートの詳細URLを未ログインで開いて登録しても招待にはならず、プロジェクト名も案内に出ない" do
      get business_project_path(secret)
      expect(response).to redirect_to(new_business_customer_session_url)
      newcomer = register("detail-url@example.com")
      expect(BusinessSignupInvitation.exists?(customer_id: newcomer.id)).to be false

      get customer_confirmation_path(confirmation_token: newcomer.confirmation_token)
      go_through_onboarding(self)
      expect(flash.to_h.values.join).not_to include("ひみつの企画")
      expect(newcomer.reload.business_project_participant?(secret)).to be false
      # 戻り先が詳細URLのままでも、開くと存在しない場合と同じ 404 になる。
      expect { follow_redirect! }.to raise_error(ActiveRecord::RecordNotFound) if response.redirect? && response.location.include?(business_project_path(secret))
    end
  end

  describe "公開範囲の変更" do
    before do
      ProjectMember.create!(project: listed, customer: community_member)
      ProjectJoinRequest.create!(project: listed, customer: create(:customer, domain_name: "business").tap { |c| CommunityCustomer.create!(community: community, customer: c) })
    end

    it "通常公開 → プライベートは確認画面を通し、メンバーは残して承認待ちの申請を取り消す" do
      sign_in owner
      patch business_project_path(listed), params: { project: { title: "名前も変更", visibility: "private" } }
      expect(response).to redirect_to(edit_business_project_visibility_path(listed, to: "private"))
      # 公開範囲以外は保存し、公開範囲はまだ変えない。
      expect(listed.reload).to have_attributes(title: "名前も変更", visibility: "listed")

      follow_redirect!
      expect(response.body).to include("承認待ちの参加申請1件は取り消されます", "いまのメンバー1人の参加はそのままです")

      patch business_project_visibility_path(listed), params: { to: "private" }
      expect(listed.reload).to be_visibility_listed

      patch business_project_visibility_path(listed), params: { to: "private", confirmed: "1" }
      expect(response).to redirect_to(business_project_path(listed))
      expect(listed.reload).to be_visibility_private
      expect(listed.project_join_requests).to be_empty
      expect(community_member.business_project_participant?(listed)).to be true

      sign_in community_member
      get business_project_path(listed)
      expect(response).to have_http_status(:ok)
    end

    it "プライベート → 通常公開・限定公開は「閲覧できる範囲が広がる」ことを確認画面に明記し、招待リンクを無効にする" do
      ProjectMember.create!(project: secret, customer: invitee)
      _link, token = issue_link

      %w[listed unlisted].each do |target|
        sign_in owner
        get edit_business_project_visibility_path(secret, to: target)
        expect(response).to have_http_status(:ok)
        warning = doc.at_css(".ba-visibility-confirm__warning").text
        expect(warning).to include("閲覧できる範囲が広がります", "コミュニティ「親コミュニティ」の参加者にも見えるようになります")
        expect(response.body).to include("コミュニティに参加していないメンバー1人は、このプロジェクトを見られなくなります", "招待リンクはすべて無効になります")
      end

      patch business_project_visibility_path(secret), params: { to: "unlisted", confirmed: "1" }
      expect(secret.reload).to be_visibility_unlisted
      expect(ProjectInvitationLink.find_by_token(token).status).to eq :revoked

      sign_in community_member
      get business_project_path(secret)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("内部の説明")
    end

    it "運営者・作成者はプライベートへの変更・プライベートからの変更をできない(選択肢にも出さない)" do
      [co_manager, creator].each do |customer|
        sign_in customer
        get edit_business_project_path(secret)
        expect(doc.at_css("select#project_visibility")).to be_nil
        expect(doc.at_css("#project-visibility .ba-static").text).to eq "プライベート"

        patch business_project_path(secret), params: { project: { visibility: "listed" } }
        expect(secret.reload).to be_visibility_private

        get edit_business_project_visibility_path(secret, to: "listed")
        expect(response).to redirect_to(business_project_path(secret))
        patch business_project_visibility_path(secret), params: { to: "listed", confirmed: "1" }
        expect(secret.reload).to be_visibility_private
      end

      sign_in co_manager
      get edit_business_project_path(listed)
      expect(doc.css("select#project_visibility option").map { |o| o["value"] }).to eq %w[listed unlisted]
      patch business_project_path(listed), params: { project: { visibility: "private" } }
      expect(listed.reload).to be_visibility_listed
    end

    it "権限の無い人がプライベートで新規作成しようとしても作成しない(通常公開にも置き換えない)" do
      allow_any_instance_of(Customer).to receive(:can_create_project_for?).and_return(true)
      sign_in co_manager
      get new_business_project_path(community_id: community.id)
      expect(doc.css("select#project_visibility option").map { |o| o["value"] }).to eq %w[listed unlisted]

      expect {
        post business_projects_path, params: { project: { community_id: community.id, title: "勝手なひみつ", visibility: "private" } }
      }.not_to change(Project, :count)
      expect(response.body).to include("プライベートのプロジェクトを作成できるのは")
    end

    it "通常公開 ⇔ 限定公開は従来どおり確認画面なしで保存する" do
      sign_in co_manager
      patch business_project_path(listed), params: { project: { visibility: "unlisted" } }
      expect(response).to redirect_to(business_project_path(listed))
      expect(listed.reload).to be_visibility_unlisted
    end
  end

  describe "親コミュニティとの関係" do
    before { ProjectMember.create!(project: secret, customer: invitee) }

    it "招待で参加した人が後からコミュニティに参加・退会しても、プライベートの参加は残る" do
      community.update!(join_approval_mode: :auto)
      expect(Business::Memberships::JoinCommunity.call(community: community, customer: invitee)).to eq :joined
      expect(invitee.business_project_participant?(secret)).to be true

      Business::Memberships::RevokeCommunityAccess.call(community: community, customer: invitee)
      expect(invitee.business_project_participant?(secret)).to be true
    end

    it "親コミュニティでアクセス停止になると、プライベートも閲覧できなくなる(参加の行も消す)" do
      Business::Memberships::RevokeCommunityAccess.call(community: community, customer: invitee, suspend: true, actor: owner)
      expect(invitee.business_project_participant?(secret)).to be false
      expect(secret.project_members.where(customer: invitee)).to be_empty
    end

    it "退出するとプロジェクトを開けなくなるため、ホームへ戻す" do
      sign_in invitee
      delete leave_business_project_path(secret)
      expect(response).to redirect_to(business_root_path)
      expect(invitee.business_project_participant?(secret)).to be false
    end

    it "通知の宛先・メンバー一覧には、コミュニティ未参加の招待メンバーも含める" do
      expect(secret.accessible_customers).to include(invitee)
      expect(secret.participating_members).to include(invitee)
      expect(secret.thread_post_notification_recipients).to include(invitee)
      expect(Business::Memberships::ProjectStatuses.for(customer: invitee, project: secret)).to eq :member
    end
  end
end
