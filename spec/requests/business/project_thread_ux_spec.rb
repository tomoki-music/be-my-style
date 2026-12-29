require "rails_helper"

# NAKAMA のプロジェクト詳細の折りたたみ・スレッド一覧へ戻るボタン・リアクションした人の一覧・スレッドの案内・@ALL。
RSpec.describe "Business プロジェクト詳細とスレッドの改善", type: :request do
  include ActiveJob::TestHelper

  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", confirm_mail: true) }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画", description: "概要の本文です", theme: "地域を元気に") }
  let(:thread_record) { ProjectThread.create!(project: project, customer: owner, title: "デザイン相談") }
  let(:poster) { create(:customer, name: "投稿する人", domain_name: "business", confirm_mail: true) }
  let(:member) { create(:customer, name: "山田メンバー", domain_name: "business", confirm_mail: true) }
  let(:community_only) { create(:customer, name: "コミュ参加者", domain_name: "business", confirm_mail: true) }

  def join_project(customer, target = project)
    CommunityCustomer.find_or_create_by!(community: target.community, customer: customer) unless target.visibility_private?
    ProjectMember.find_or_create_by!(project: target, customer: customer)
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def post_to_thread(body, target_thread = thread_record, target_project = project)
    post business_project_thread_project_chats_path(target_project, target_thread), params: { project_chat: { body: body } }
  end

  before do
    CommunityCustomer.find_or_create_by!(community: community, customer: owner)
    join_project(poster)
    join_project(member)
    CommunityCustomer.find_or_create_by!(community: community, customer: community_only)
  end

  describe "① プロジェクト詳細の折りたたみ" do
    it "参加者: 名前と「詳細を見る」の直後にスレッド欄。作成者・参加方式・テーマ・概要・参加状況は閉じた details の中(カバーは常に表示)" do
      thread_record
      sign_in member
      get business_project_path(project)

      head = page.at_css(".ba-project-head")
      expect(head.at_css("h1").text).to eq "新サービス企画"
      details = head.at_css("details#project-details")
      expect(details).to be_present
      expect(details.has_attribute?("open")).to be false
      expect(details.at_css("summary").text).to include("詳細を見る", "詳細を閉じる")
      content = details.at_css(".ba-project-details__content")
      # カバー画像は未設定なら出さず、設定時は details の外(常に表示)。プロジェクト用の詳細仕様は nakama_thread_image_collapse_spec。
      expect(head.at_css(".ba-profile__cover")).to be_nil
      expect(content.text).to include("作成：オーナー", "参加方式", "地域を元気に", "概要の本文です", "参加中")
      expect(head.css(".ba-project-details__content ~ *, .ba-project-head > .ba-profile__body > .ba-join")).to be_empty

      # 見出しのカードの次がスレッド欄(目次・概要カードを挟まない)。
      expect(page.at_css(".ba-project-head + section#threads")).to be_present
      expect(page.at_css(".ba-sectnav")).to be_nil
      expect(page.css("#threads .ba-thread-list__title, #threads a").map(&:text).join).to include("デザイン相談")
    end

    it "未参加者: 「参加する」ボタンは折りたたまずに出す" do
      project.update!(join_approval_mode: :auto) if Project.respond_to?(:join_approval_modes) && Project.join_approval_modes.key?("auto")
      sign_in community_only
      get business_project_path(project)

      join = page.at_css(".ba-project-head > .ba-profile__body > .ba-join")
      expect(join).to be_present
      expect(join.ancestors("details")).to be_empty
      expect(join.css("a.ba-btn--primary, summary.ba-btn--primary").map(&:text).join).to match(/参加/)
      expect(page.at_css("section.ba-locked")).to be_present
    end

    it "承認待ち・アクセス停止の案内も折りたたまずに出す" do
      ProjectJoinRequest.create!(project: project, customer: community_only)
      sign_in community_only
      get business_project_path(project)
      join = page.at_css(".ba-project-head > .ba-profile__body > .ba-join")
      expect(join.text).to include("申請を取り消す")

      Business::Memberships::RevokeProjectAccess.call(project: project, customer: member, suspend: true, actor: owner)
      sign_in member
      get business_project_path(project)
      join = page.at_css(".ba-project-head > .ba-profile__body > .ba-join")
      expect(join.text).to include("再参加・再申請はできません")
    end

    it "管理者には編集・メンバー管理への導線を折りたたまずに出し、招待用URLは最下部のまま" do
      sign_in owner
      get business_project_path(project)

      manage = page.at_css(".manage-bar, nav[aria-label*='管理']") || page.css("a").find { |a| a["href"] == edit_business_project_path(project) }&.parent
      expect(manage).to be_present
      expect(manage.ancestors("details")).to be_empty
      expect(page.css("a").map { |a| a["href"] }).to include(edit_business_project_path(project), members_business_project_path(project))

      share = page.at_css(".ba-share")
      expect(share).to be_present
      expect(share.ancestors("details")).to be_empty
      # 招待用URLはスレッド欄・メンバー欄より後ろ。
      html = response.body
      expect(html.index("ba-share")).to be > html.index("project-members-title")
    end
  end

  describe "② スレッド一覧へ戻るボタン" do
    it "投稿一覧・入力欄・スタンプのカードの外、ページ本文の最下部に青いボタンで置く" do
      sign_in member
      get business_project_thread_path(project, thread_record)

      back = page.at_css(".ba-thread-back a")
      expect(back.text).to include("スレッド一覧へ")
      expect(back["href"]).to eq business_project_threads_path(project)
      html = response.body
      expect(html.index("ba-thread-back")).to be > html.index("business-chat-form")
      expect(html.index("ba-thread-back")).to be > html.index("ba-conversation__compose")
      # 会話のカードの外(カードの後ろ)で、青いボタン(ba-btn--primary)。
      expect(page.at_css(".ba-conversation .ba-thread-back")).to be_nil
      expect(page.at_css(".ba-conversation ~ .ba-thread-back")).to be_present
      expect(back["class"]).to include("ba-btn--primary")
      # パンくずの「スレッド」へのリンクは残す。
      expect(page.css(".ba-breadcrumb a").map { |a| a["href"] }).to include(business_project_threads_path(project))
    end
  end

  describe "③ リアクションした人" do
    let!(:chat) { ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain, body: "見てください") }
    let(:withdrawn) { create(:customer, name: "やめた人", domain_name: "business") }

    before do
      ProjectChatReaction.create!(project_chat: chat, customer: owner, reaction_type: "thumbs_up")
      ProjectChatReaction.create!(project_chat: chat, customer: poster, reaction_type: "thumbs_up")
      ProjectChatReaction.create!(project_chat: chat, customer: member, reaction_type: "tada")
      join_project(withdrawn)
      ProjectChatReaction.create!(project_chat: chat, customer: withdrawn, reaction_type: "eyes")
      withdrawn.update!(is_deleted: true)
    end

    it "一覧ボタンは付け外しのボタンとは別で、リアクションが無い投稿では隠す" do
      empty_chat = ProjectChat.create!(project: project, project_thread: thread_record, customer: owner, content_format: :plain, body: "まだ")
      sign_in poster
      get business_project_thread_path(project, thread_record)

      who = page.at_css("#post-project_chat-#{chat.id} a.ba-reaction-who")
      expect(who["href"]).to eq business_project_thread_project_chat_reaction_path(project, thread_record, chat)
      expect(who.ancestors("form")).to be_empty
      expect(who.parent.has_attribute?("hidden")).to be false
      expect(page.at_css("#post-project_chat-#{empty_chat.id} .ba-reactions__who-item").has_attribute?("hidden")).to be true
      expect(page.css("#post-project_chat-#{chat.id} .ba-reaction").size).to eq 5
    end

    it "種類ごとに名前とアバターを出し、見るだけではリアクションは変わらない(XHR は一覧部分だけ)" do
      sign_in poster
      expect {
        get business_project_thread_project_chat_reaction_path(project, thread_record, chat), headers: { "X-Requested-With" => "XMLHttpRequest" }
      }.not_to(change { chat.reactions.order(:id).pluck(:customer_id, :reaction_type) })

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("<html")
      groups = page.css(".ba-reactors__group")
      expect(groups.map { |g| g.at_css(".ba-reactors__emoji").text }).to eq %w[👍 🎉 👀]
      expect(groups[0].css(".ba-person__name").map(&:text)).to eq %w[オーナー 投稿する人]
      expect(groups[0].css(".ba-person__avatar img").size).to eq 2
      expect(groups[1].css(".ba-person__name").map(&:text)).to eq %w[山田メンバー]
      expect(groups[2].css(".ba-person__name").map(&:text)).to eq [ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL]
      expect(response.body).not_to include("やめた人")

      get business_project_thread_project_chat_reaction_path(project, thread_record, chat)
      expect(response.body).to include("<html")
      expect(page.at_css("h1").text).to eq "リアクションした人"
    end

    it "スレッドと同じ閲覧権限: 非参加者・アクセス停止は戻し、別プロジェクトの投稿 ID・非参加のプライベートは見つからない" do
      sign_in community_only
      get business_project_thread_project_chat_reaction_path(project, thread_record, chat)
      expect(response).to redirect_to(business_project_path(project))
      expect(response.body).not_to include("オーナー")

      Business::Memberships::RevokeProjectAccess.call(project: project, customer: poster, suspend: true, actor: owner)
      sign_in poster
      get business_project_thread_project_chat_reaction_path(project, thread_record, chat)
      expect(response).to have_http_status(:redirect)

      other_project = Project.create!(community: community, customer: owner, title: "別企画")
      join_project(member, other_project)
      sign_in member
      expect {
        get business_project_thread_project_chat_reaction_path(other_project, ProjectThread.general_for!(other_project), chat)
      }.to raise_error(ActiveRecord::RecordNotFound)

      secret = Project.create!(community: community, customer: owner, title: "ひみつ", visibility: :private)
      secret_thread = ProjectThread.general_for!(secret)
      secret_chat = ProjectChat.create!(project: secret, project_thread: secret_thread, customer: owner, content_format: :plain, body: "内部")
      expect {
        get business_project_thread_project_chat_reaction_path(secret, secret_thread, secret_chat)
      }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "④ スレッドの案内" do
    let!(:other_thread) { ProjectThread.create!(project: project, customer: owner, title: "日程調整") }

    def announce(thread_id, message: "見てください", target_project: project)
      post business_project_announcements_path(target_project), params: { project_announcement: { project_thread_id: thread_id, message: message } }
    end

    it "オーナーだけに「このスレッドを案内する」を出し、案内先は同じプロジェクトのスレッドから選べる" do
      sign_in owner
      get business_project_thread_path(project, thread_record)
      link = page.css(".ba-thread-header__actions a").find { |a| a.text.include?("このスレッドを案内する") }
      expect(link["href"]).to eq new_business_project_announcement_path(project, thread_id: thread_record.id)

      other_project = Project.create!(community: community, customer: owner, title: "別企画")
      foreign_thread = ProjectThread.create!(project: other_project, customer: owner, title: "別のスレッド")
      get link["href"]
      options = page.css("select#project_announcement_project_thread_id option")
      expect(options.map(&:text)).to include("デザイン相談", "日程調整")
      expect(options.map(&:text)).not_to include("別のスレッド")
      expect(options.find { |o| o["selected"] }.text).to eq "デザイン相談"

      expect { announce(foreign_thread.id) }.not_to change(ProjectAnnouncement, :count)
      expect(response).to have_http_status(:unprocessable_entity)

      sign_in member
      get business_project_thread_path(project, thread_record)
      expect(response.body).not_to include("このスレッドを案内する")
      expect { announce(thread_record.id) }.not_to change(ProjectAnnouncement, :count)
      expect(response).to redirect_to(business_project_path(project))
    end

    it "案内すると参加者(作成者を除く)へ画面内の通知とメールを1件ずつ送り、表示・通知・メールからスレッドへ進める" do
      BusinessNotificationSetting.create!(customer: poster, email_enabled: false, in_app_enabled: true)
      sign_in owner
      expect { announce(other_thread.id) }
        .to have_enqueued_mail(BusinessProjectChatMailer, :thread_announcement_mail).exactly(1).times # member のみ(poster はメールオフ)
      announcement = ProjectAnnouncement.last
      expect(response).to redirect_to(business_project_thread_path(project, other_thread))
      expect(announcement.notifications.pluck(:visited_id)).to contain_exactly(poster.id, member.id)

      # 二重送信しても案内・通知は増えない。
      expect { announce(other_thread.id) }.not_to change(Notification, :count)
      expect(ProjectAnnouncement.count).to eq 1

      perform_enqueued_jobs
      mail = ActionMailer::Base.deliveries.find { |m| m.to == [member.email] }
      expect(mail.subject).to eq "参加中のプロジェクトでスレッドが案内されました"
      expect(mail.body.decoded).to include("日程調整", "見てください", "/business/projects/#{project.id}/threads/#{other_thread.id}")

      sign_in member
      get business_project_path(project)
      item = page.at_css("#threads .ba-announcement")
      expect(item.at_css("a")["href"]).to eq business_project_thread_path(project, other_thread)
      expect(item.text).to include("日程調整", "見てください", "オーナー")
      expect(item.at_css(".ba-announcement__remove")).to be_nil

      get business_project_threads_path(project)
      expect(page.at_css(".ba-announcement a")["href"]).to eq business_project_thread_path(project, other_thread)

      get business_notifications_path
      notice = page.css(".ba-notification").find { |n| n.text.include?("スレッドを案内しました") }
      expect(notice["href"]).to eq business_project_thread_path(project, other_thread)
      expect(notice.text).to include("新サービス企画", "日程調整")
    end

    it "Web Push の文面は本文を載せず「スレッドを案内しました」、タップ先は通知一覧" do
      announcement = ProjectAnnouncement.create!(project: project, project_thread: other_thread, customer: owner, message: "ひみつの話")
      notification = Notification.create!(visitor: owner, visited: member, action: Notification::BUSINESS_PROJECT_ANNOUNCEMENT_ACTION,
                                          project: project, project_announcement: announcement)
      payload = Business::WebPush::Payload.build(notification, recipient: member, unread_count: 1)
      expect(payload).to include(body: "オーナーがスレッドを案内しました", url: "/business/notifications")
      expect(payload.to_json).not_to include("ひみつの話", "日程調整")
    end

    it "案内先のスレッドが削除されたら、スレッド名を出さずに「削除されました」と案内し、メールは送らない" do
      sign_in owner
      announce(other_thread.id)
      announcement = ProjectAnnouncement.last
      delete business_project_thread_path(project, other_thread)
      expect(announcement.reload.project_thread_id).to be_nil

      perform_enqueued_jobs
      expect(ActionMailer::Base.deliveries).to be_empty

      sign_in member
      get business_project_path(project)
      item = page.at_css(".ba-announcement")
      expect(item.text).to include("案内先のスレッドは削除されました")
      expect(item.at_css("a")).to be_nil
      expect(response.body).not_to include("日程調整")

      get business_notifications_path
      notice = page.css(".ba-notification").find { |n| n.text.include?("スレッドを案内しました") }
      expect(notice["href"]).to eq business_project_threads_path(project)
      expect(notice.text).to include("案内先のスレッドは削除されました")
      expect(response.body).not_to include("日程調整")
    end

    it "閲覧権限がなくなった人には案内の通知を出さず、メール・Push も送らない" do
      sign_in owner
      announce(other_thread.id)
      follow_redirect! # 作成者の画面の「案内しました」の表示をここで消化する
      ProjectMember.where(project: project, customer: member).destroy_all

      perform_enqueued_jobs
      expect(ActionMailer::Base.deliveries.map(&:to)).not_to include([member.email])
      notification = Notification.find_by(visited_id: member.id, action: Notification::BUSINESS_PROJECT_ANNOUNCEMENT_ACTION)
      expect(Business::NotificationVisibility.new(member).viewable?(notification)).to be false
      expect(Business::UnreadNotificationCount.call(member)).to eq 0

      sign_in member
      get business_notifications_path
      expect(response.body).not_to include("スレッドを案内しました", "日程調整")
      get business_project_path(project)
      expect(page.at_css(".ba-announcement")).to be_nil
    end

    it "取り消すと案内と届いた通知を消す" do
      sign_in owner
      announce(other_thread.id)
      announcement = ProjectAnnouncement.last
      expect { delete business_project_announcement_path(project, announcement) }
        .to change(ProjectAnnouncement, :count).by(-1)
        .and change { Notification.where(project_announcement_id: announcement.id).count }.to(0)
    end
  end

  describe "⑤ @ALL" do
    let(:all_token) { "[@ALL](customer:all)" }
    let(:pending_person) { create(:customer, name: "承認待ちの人", domain_name: "business", confirm_mail: true) }
    let(:suspended_person) { create(:customer, name: "停止された人", domain_name: "business", confirm_mail: true) }
    let(:left_person) { create(:customer, name: "退出した人", domain_name: "business", confirm_mail: true) }
    let(:withdrawn_person) { create(:customer, name: "退会した人", domain_name: "business", confirm_mail: true) }

    before do
      CommunityCustomer.find_or_create_by!(community: community, customer: pending_person)
      ProjectJoinRequest.create!(project: project, customer: pending_person)
      join_project(suspended_person)
      Business::Memberships::RevokeProjectAccess.call(project: project, customer: suspended_person, suspend: true, actor: owner)
      join_project(left_person)
      ProjectMember.where(project: project, customer: left_person).destroy_all
      join_project(withdrawn_person)
      withdrawn_person.update!(is_deleted: true)
    end

    it "メンション候補の先頭に「ALL（参加者全員）」を出す(検索語 all / 全員 でも出る)" do
      sign_in poster
      get mention_candidates_business_project_path(project)
      first = JSON.parse(response.body).first
      expect(first).to include("id" => "all", "name" => "ALL", "display_name" => "ALL（参加者全員）")

      %w[a al all ALL ａｌｌ 全員].each do |query|
        get mention_candidates_business_project_path(project), params: { q: query }
        expect(JSON.parse(response.body).map { |c| c["id"] }).to include("all"), query
      end
      get mention_candidates_business_project_path(project), params: { q: "山田" }
      expect(JSON.parse(response.body).map { |c| c["id"] }).not_to include("all")
    end

    it "現在の参加者全員(投稿者本人・未参加・承認待ち・アクセス停止・退出・退会は除く)をメンションし、個別メンションと重なっても1人1件" do
      sign_in poster
      expect { post_to_thread("#{all_token} [@山田メンバー](customer:#{member.id}) 集合です") }
        .to have_enqueued_mail(BusinessProjectChatMailer, :thread_post_mail).exactly(2).times # owner・member
      chat = ProjectChat.last
      expect(chat.mentions.pluck(:customer_id)).to contain_exactly(owner.id, member.id)
      expect(Notification.where(project_chat_id: chat.id).pluck(:visited_id)).to contain_exactly(owner.id, member.id)

      perform_enqueued_jobs
      mails = ActionMailer::Base.deliveries.select { |m| m.subject == "プロジェクトのスレッドであなたがメンションされました" }
      expect(mails.map(&:to)).to contain_exactly([owner.email], [member.email])
      expect(mails.first.body.decoded).to include("@ALL @山田メンバー 集合です")
      expect(mails.first.body.decoded).not_to include("customer:")

      get business_project_thread_path(project, thread_record)
      body = page.at_css("#post-project_chat-#{chat.id} .ba-bubble__body")
      expect(body.css(".ba-mention").map(&:text)).to eq ["@ALL", "@山田メンバー"]
      expect(body.text).not_to include("customer:")

      sign_in owner
      get business_notifications_path
      expect(page.at_css(".ba-notifications").text).to include("投稿する人がスレッドであなたをメンションしました")
    end

    it "既存の通知設定に従う(メールをオフにした人には送らない)" do
      BusinessNotificationSetting.create!(customer: member, email_enabled: false, in_app_enabled: true)
      sign_in poster
      expect { post_to_thread("#{all_token} お知らせ") }
        .to have_enqueued_mail(BusinessProjectChatMailer, :thread_post_mail).exactly(1).times # owner のみ
      expect(ProjectChat.last.mentions.pluck(:customer_id)).to contain_exactly(owner.id, member.id)
    end

    it "候補を選ばずに書いた「@all」はメンションにならず、通常の投稿通知だけが通知設定どおりに届く" do
      BusinessNotificationSetting.create!(customer: member, email_enabled: false, in_app_enabled: true)
      sign_in poster
      expect { post_to_thread("@all ＠ALL と書いただけ") }
        .to have_enqueued_mail(BusinessProjectChatMailer, :thread_post_mail).exactly(1).times # owner のみ(member はメールをオフ)
      chat = ProjectChat.last
      expect(chat.mentions).to be_empty
      expect(Notification.where(project_chat_id: chat.id).pluck(:visited_id)).to contain_exactly(owner.id, member.id)

      perform_enqueued_jobs
      mails = ActionMailer::Base.deliveries.select { |m| m.to == [owner.email] }
      expect(mails.map(&:subject)).to eq ["参加中のプロジェクトに新しいコメントが届きました！"]

      sign_in member
      get business_notifications_path
      expect(page.at_css(".ba-notifications").text).to include("投稿する人がスレッドに投稿しました")
      expect(page.at_css(".ba-notifications").text).not_to include("メンションしました")
    end

    it "プライベートプロジェクトでは、親コミュニティ未所属の招待参加者も対象にする" do
      secret = Project.create!(community: community, customer: owner, title: "ひみつ", visibility: :private)
      secret_thread = ProjectThread.general_for!(secret)
      invited = create(:customer, name: "招待された人", domain_name: "business", confirm_mail: true)
      ProjectMember.create!(project: secret, customer: invited)
      ProjectMember.create!(project: secret, customer: poster)

      sign_in poster
      post_to_thread("#{all_token} 共有です", secret_thread, secret)
      chat = ProjectChat.last
      expect(chat.mentions.pluck(:customer_id)).to contain_exactly(owner.id, invited.id)
      expect(Notification.where(project_chat_id: chat.id).pluck(:visited_id)).to contain_exactly(owner.id, invited.id)
    end

    it "投稿できない人(コミュニティだけの参加者)は @ALL も使えない" do
      sign_in community_only
      expect { post_to_thread("#{all_token} どうも") }.not_to change(ProjectChat, :count)
      get mention_candidates_business_project_path(project)
      expect(response).to have_http_status(:forbidden)
    end
  end
end
