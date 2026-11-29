require "rails_helper"

# NAKAMA のスレッド: 吹き出し表示・リアクション(5種類・1人1種類)・@メンション(候補・表示・通知・メール)。
RSpec.describe "Business スレッドの吹き出し・リアクション・メンション", type: :request do
  include ActiveJob::TestHelper

  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", confirm_mail: true) }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画") }
  let(:thread_record) { ProjectThread.create!(project: project, customer: owner, title: "デザイン相談") }
  let(:poster) { create(:customer, name: "投稿する人", domain_name: "business", confirm_mail: true) }
  let(:member) { create(:customer, name: "山田メンバー", domain_name: "business", confirm_mail: true) }
  let(:outsider) { create(:customer, name: "山田部外者", domain_name: "business", confirm_mail: true) }
  let(:community_only) { create(:customer, name: "山田コミュ参加者", domain_name: "business", confirm_mail: true) }

  def join_project(customer, target = project)
    CommunityCustomer.find_or_create_by!(community: target.community, customer: customer) unless target.visibility_private?
    ProjectMember.find_or_create_by!(project: target, customer: customer)
  end

  def mention(customer, name = customer.name)
    "[@#{name}](customer:#{customer.id})"
  end

  def post_to_thread(body, target_thread = thread_record, target_project = project)
    post business_project_thread_project_chats_path(target_project, target_thread), params: { project_chat: { body: body } }
  end

  def react(chat, type, format: :html, target_project: project)
    path = business_project_thread_project_chat_reaction_path(target_project, chat.project_thread, chat)
    headers = format == :json ? { "Accept" => "application/json" } : {}
    patch path, params: { reaction_type: type }, headers: headers
  end

  def page
    Nokogiri::HTML(response.body)
  end

  before do
    CommunityCustomer.find_or_create_by!(community: community, customer: owner)
    join_project(poster)
    join_project(member)
    CommunityCustomer.find_or_create_by!(community: community, customer: community_only)
  end

  describe "吹き出し表示" do
    it "自分の投稿は右(--mine・名前なし)、ほかの人の投稿は左(名前・アバター付き)。改行・URL・時刻・削除を出す" do
      ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain,
                          body: "1行目\n2行目 https://example.com/#{'a' * 200}")
      mine = ProjectChat.create!(project: project, project_thread: thread_record, customer: poster, content_format: :plain, body: "自分の投稿")

      sign_in poster
      get business_project_thread_path(project, thread_record)

      bubbles = page.css(".ba-bubble")
      expect(bubbles.size).to eq 2
      other, own = bubbles.to_a
      expect(other["class"]).not_to include("ba-bubble--mine")
      expect(other.at_css(".ba-bubble__name").text).to eq "山田メンバー"
      expect(other.at_css(".ba-bubble__avatar img")).to be_present
      expect(other.at_css(".ba-bubble__body br")).to be_present
      expect(other.at_css(".ba-bubble__body a[href^='https://example.com/']")).to be_present
      expect(other.at_css(".ba-bubble__time")).to be_present
      expect(other.at_css(".ba-bubble__delete")).to be_nil

      expect(own["class"]).to include("ba-bubble--mine")
      expect(own.at_css(".ba-bubble__name")).to be_nil
      expect(own.at_css(".ba-bubble__avatar")).to be_nil
      expect(own.at_css(".ba-bubble__delete")["href"]).to eq business_project_thread_project_chat_path(project, thread_record, mine)
    end
  end

  describe "リアクション" do
    let!(:chat) { ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain, body: "見てください") }

    it "5種類を出し、付ける・同じ種類で取り消す・別の種類で切り替える(1人1種類)" do
      sign_in poster
      get business_project_thread_path(project, thread_record)
      expect(page.css("#post-project_chat-#{chat.id} .ba-reaction").map { |b| b.at_css(".ba-reaction__emoji").text }).to eq %w[👍 ❤️ 😄 🎉 👀]

      react(chat, "heart")
      expect(response).to redirect_to(business_project_thread_path(project, thread_record, anchor: "post-project_chat-#{chat.id}"))
      expect(chat.reactions.pluck(:customer_id, :reaction_type)).to eq [[poster.id, "heart"]]

      react(chat, "tada")
      expect(chat.reactions.pluck(:customer_id, :reaction_type)).to eq [[poster.id, "tada"]]

      react(chat, "tada")
      expect(chat.reactions.count).to eq 0
    end

    it "種類ごとの件数と自分が付けた状態を表示し、JSON でも同じ状態を返す" do
      ProjectChatReaction.create!(project_chat: chat, customer: member, reaction_type: "thumbs_up")
      ProjectChatReaction.create!(project_chat: chat, customer: owner, reaction_type: "thumbs_up")

      sign_in poster
      react(chat, "thumbs_up", format: :json)
      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["mine"]).to eq "thumbs_up"
      expect(body["reactions"].find { |r| r["type"] == "thumbs_up" }).to include("count" => 3, "mine" => true)
      expect(body["reactions"].find { |r| r["type"] == "eyes" }).to include("count" => 0, "mine" => false)

      get business_project_thread_path(project, thread_record)
      thumbs = page.at_css("#post-project_chat-#{chat.id} .ba-reaction[data-reaction-type='thumbs_up']")
      expect(thumbs["class"]).to include("is-mine")
      expect(thumbs["aria-pressed"]).to eq "true"
      expect(thumbs.at_css(".ba-reaction__count").text).to eq "3"
      expect(page.at_css("#post-project_chat-#{chat.id} .ba-reaction[data-reaction-type='eyes'] .ba-reaction__count").has_attribute?("hidden")).to be true
    end

    it "存在しない種類は保存しない" do
      sign_in poster
      react(chat, "angry", format: :json)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(chat.reactions.count).to eq 0
    end

    it "プロジェクトの参加者でない人(コミュニティ参加者・アクセス停止された人)はサーバー側で付けられない" do
      sign_in community_only
      react(chat, "heart")
      expect(chat.reactions.count).to eq 0

      Business::Memberships::RevokeProjectAccess.call(project: project, customer: member, suspend: true, actor: owner)
      sign_in member
      react(chat, "heart")
      expect(chat.reactions.count).to eq 0
    end

    it "別のプロジェクト・スレッドの投稿 ID を指定しても操作できない" do
      other_project = Project.create!(community: community, customer: owner, title: "別企画")
      other_thread = ProjectThread.general_for!(other_project)
      other_chat = ProjectChat.create!(project: other_project, project_thread: other_thread, customer: owner, content_format: :plain, body: "別")

      sign_in poster
      expect {
        patch business_project_thread_project_chat_reaction_path(project, thread_record, other_chat), params: { reaction_type: "heart" }
      }.to raise_error(ActiveRecord::RecordNotFound)
      expect(other_chat.reactions.count).to eq 0
    end

    it "プライベートプロジェクトの非参加者には存在も見せない" do
      secret = Project.create!(community: community, customer: owner, title: "ひみつ", visibility: :private)
      secret_thread = ProjectThread.general_for!(secret)
      secret_chat = ProjectChat.create!(project: secret, project_thread: secret_thread, customer: owner, content_format: :plain, body: "内部")

      sign_in poster
      expect {
        patch business_project_thread_project_chat_reaction_path(secret, secret_thread, secret_chat), params: { reaction_type: "heart" }
      }.to raise_error(ActiveRecord::RecordNotFound)
      expect(secret_chat.reactions.count).to eq 0
    end
  end

  describe "メンション候補" do
    it "そのプロジェクトの参加者だけを返し、自分・コミュニティだけの参加者・部外者は出さない" do
      sign_in poster
      get mention_candidates_business_project_path(project), params: { q: "山田" }
      expect(response).to have_http_status(:ok)
      names = JSON.parse(response.body).map { |c| c["name"] }
      expect(names).to eq ["山田メンバー"]
    end

    it "参加者でない人には候補を返さない。プライベートプロジェクトの非参加者には存在も見せない" do
      sign_in community_only
      get mention_candidates_business_project_path(project)
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("山田メンバー")

      secret = Project.create!(community: community, customer: owner, title: "ひみつ", visibility: :private)
      invited = create(:customer, name: "招待された人", domain_name: "business")
      ProjectMember.create!(project: secret, customer: invited)
      expect { get mention_candidates_business_project_path(secret) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "プライベートプロジェクトでは、親コミュニティに所属していない招待参加者も候補に出る" do
      secret = Project.create!(community: community, customer: owner, title: "ひみつ", visibility: :private)
      invited = create(:customer, name: "招待された人", domain_name: "business")
      ProjectMember.create!(project: secret, customer: invited)

      sign_in owner
      get mention_candidates_business_project_path(secret)
      expect(JSON.parse(response.body).map { |c| c["name"] }).to include("招待された人")
    end

    it "退出・アクセス停止・退会した人は候補から外れる" do
      Business::Memberships::RevokeProjectAccess.call(project: project, customer: member, suspend: true, actor: owner)
      sign_in poster
      get mention_candidates_business_project_path(project)
      expect(JSON.parse(response.body).map { |c| c["name"] }).not_to include("山田メンバー")
    end
  end

  describe "メンションの保存・表示" do
    it "参加者だけをメンションとして記録し、表示は現在の名前の目印にする。参加者以外は文字のまま" do
      sign_in poster
      post_to_thread("#{mention(member)} と #{mention(outsider)} と #{mention(poster)} 確認お願いします")
      chat = ProjectChat.last
      expect(chat.mentions.pluck(:customer_id)).to eq [member.id]

      member.update!(name: "山田メンバー(改名)")
      get business_project_thread_path(project, thread_record)
      body = page.at_css("#post-project_chat-#{chat.id} .ba-bubble__body")
      expect(body.css(".ba-mention").map(&:text)).to eq ["@山田メンバー(改名)"]
      expect(body.text).to include("@山田部外者", "@投稿する人")
      expect(body.text).not_to include("customer:")
    end

    it "メンションの記法を使って HTML を差し込めない" do
      sign_in poster
      post_to_thread("#{mention(member, '<b>x</b>')} <script>alert(1)</script>")
      get business_project_thread_path(project, thread_record)
      body = page.at_css(".ba-bubble__body")
      expect(body.at_css("script, b")).to be_nil
      expect(body.at_css(".ba-mention").text).to eq "@山田メンバー"
    end
  end

  describe "メンションの通知" do
    it "メンションされた人への通知は、同じ投稿の通常の通知と同じ1件だけ。一覧とメールで「メンションされた」と分かる" do
      sign_in poster
      expect { post_to_thread("#{mention(member)} 見てください") }
        .to have_enqueued_mail(BusinessProjectChatMailer, :thread_post_mail).exactly(2).times # member・owner
      chat = ProjectChat.last
      expect(Notification.where(project_chat_id: chat.id).pluck(:visited_id)).to contain_exactly(member.id, owner.id)

      perform_enqueued_jobs
      mention_mail = ActionMailer::Base.deliveries.find { |m| m.to == [member.email] }
      normal_mail = ActionMailer::Base.deliveries.find { |m| m.to == [owner.email] }
      expect(mention_mail.subject).to eq "プロジェクトのスレッドであなたがメンションされました"
      expect(mention_mail.body.decoded).to include("あなたをメンションしました", "@山田メンバー 見てください")
      expect(mention_mail.body.decoded).not_to include("customer:")
      expect(normal_mail.subject).to eq "参加中のプロジェクトに新しいコメントが届きました！"

      sign_in member
      get business_notifications_path
      expect(page.at_css(".ba-notifications").text).to include("投稿する人がスレッドであなたをメンションしました")
      sign_in owner
      get business_notifications_path
      expect(page.at_css(".ba-notifications").text).to include("投稿する人がスレッドに投稿しました")
    end

    it "既存の通知設定に従う(メールをオフにした人にはメンションでもメールを送らない)" do
      BusinessNotificationSetting.create!(customer: member, email_enabled: false, in_app_enabled: true)
      sign_in poster
      expect { post_to_thread("#{mention(member)} 見てください") }
        .to have_enqueued_mail(BusinessProjectChatMailer, :thread_post_mail).exactly(1).times # owner のみ
    end

    it "参加者でない人をメンション記法で書いても、通知・メールは届かない" do
      sign_in poster
      post_to_thread("#{mention(outsider)} #{mention(community_only)}")
      chat = ProjectChat.last
      expect(Notification.where(project_chat_id: chat.id).pluck(:visited_id)).not_to include(outsider.id, community_only.id)
      expect(chat.mentions).to be_empty
    end

    it "メンション後に退出した人のメールは送らず、通知一覧ではプロジェクトの内容を出さない" do
      sign_in poster
      post_to_thread("#{mention(member)} 見てください")
      ProjectMember.where(project: project, customer: member).destroy_all

      perform_enqueued_jobs
      expect(ActionMailer::Base.deliveries.map(&:to)).not_to include([member.email])

      sign_in member
      get business_notifications_path
      list = page.at_css(".ba-notifications").text
      expect(list).to include("閲覧できなくなったプロジェクトの通知です")
      expect(list).not_to include("メンション", "新サービス企画", "デザイン相談")
    end
  end
end
