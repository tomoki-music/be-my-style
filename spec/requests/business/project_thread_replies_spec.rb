require "rails_helper"

# NAKAMA のスレッド: メッセージへの返信(返信先の検証・引用の表示・削除された元のメッセージ・通知の文面と重複防止)。
# データはすべて架空。
RSpec.describe "Business スレッドのメッセージへの返信", type: :request do
  include ActiveJob::TestHelper

  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", confirm_mail: true) }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画") }
  let(:thread_record) { ProjectThread.create!(project: project, customer: owner, title: "デザイン相談") }
  let(:other_thread) { ProjectThread.create!(project: project, customer: owner, title: "日程調整") }
  let(:poster) { create(:customer, name: "返信する人", domain_name: "business", confirm_mail: true) }
  let(:member) { create(:customer, name: "山田メンバー", domain_name: "business", confirm_mail: true) }
  let(:third) { create(:customer, name: "佐藤メンバー", domain_name: "business", confirm_mail: true) }
  let!(:original) do
    ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain,
                        body: "#{'デザイン案を共有します。' * 10}最後の文")
  end

  def join_project(customer)
    CommunityCustomer.find_or_create_by!(community: community, customer: customer)
    ProjectMember.find_or_create_by!(project: project, customer: customer)
  end

  def post_reply(params, target_thread = thread_record)
    post business_project_thread_project_chats_path(project, target_thread), params: { project_chat: params }
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def upload(name)
    Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/business_chat", name))
  end

  before do
    CommunityCustomer.find_or_create_by!(community: community, customer: owner)
    [poster, member, third].each { |customer| join_project(customer) }
  end

  describe "返信の保存と返信先の検証" do
    before { sign_in poster }

    it "同じスレッドのメッセージに返信でき、送った返信の位置へ戻る" do
      expect { post_reply(body: "確認しました", reply_to_id: original.id) }.to change(ProjectChat, :count).by(1)

      reply = ProjectChat.order(:id).last
      expect(reply.reply_to).to eq original
      expect(response).to redirect_to(business_project_thread_path(project, thread_record, anchor: "post-project_chat-#{reply.id}"))
    end

    it "返信先を付けなければ通常の投稿になる" do
      post_reply(body: "通常の投稿", reply_to_id: "")
      expect(ProjectChat.order(:id).last.reply_to_id).to be_nil
    end

    it "画像だけ・スタンプだけでも返信できる" do
      post_reply(attachments: [upload("photo.png")], reply_to_id: original.id)
      post_reply(stamp_type: "animal_got_it", reply_to_id: original.id)

      expect(ProjectChat.order(:id).last(2).map(&:reply_to_id)).to eq [original.id, original.id]
    end

    it "画像・添付・スタンプだけの投稿にも返信でき、引用には何の投稿かが出る" do
      image_only = ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain,
                                       attachments: [upload("photo.png")])
      stamp_only = ProjectChat.create!(project: project, project_thread: thread_record, customer: member, stamp_type: "animal_got_it")
      document_only = ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain,
                                          attachments: [upload("sample.pdf")])

      [image_only, stamp_only, document_only].each { |chat| post_reply(body: "返信です", reply_to_id: chat.id) }
      get business_project_thread_path(project, thread_record)

      quotes = page.css(".ba-bubble__quote-text").map(&:text)
      expect(quotes).to eq ["画像（1枚）", "スタンプ「#{stamp_only.stamp_label}」", "添付ファイル（1件）"]
      expect(page.at_css("[data-reply-to='#{stamp_only.id}']")["data-reply-excerpt"]).to eq "スタンプ「#{stamp_only.stamp_label}」"
    end

    it "別のスレッド・別のプロジェクト・存在しないメッセージには返信できない(保存せず理由を出し、本文の復元を指示する)" do
      in_other_thread = ProjectChat.create!(project: project, project_thread: other_thread, customer: member, body: "別スレッド")
      other_project = Project.create!(community: community, customer: owner, title: "別プロジェクト")
      in_other_project = ProjectChat.create!(project: other_project, project_thread: ProjectThread.general_for!(other_project),
                                             customer: owner, body: "別プロジェクト")

      [in_other_thread.id, in_other_project.id, ProjectChat.maximum(:id) + 100, "abc"].each do |reply_to_id|
        expect { post_reply(body: "不正な返信", reply_to_id: reply_to_id) }.not_to change(ProjectChat, :count)
        expect(response).to redirect_to(business_project_thread_path(project, thread_record))
        expect(flash[:alert]).to include("返信先のメッセージが見つかりませんでした")
        expect(flash[:business_chat_restore_draft]).to be true
      end
    end

    it "削除されたメッセージには返信できない" do
      original_id = original.id
      original.destroy!

      expect { post_reply(body: "遅れて返信", reply_to_id: original_id) }.not_to change(ProjectChat, :count)
      expect(flash[:alert]).to include("返信先のメッセージが見つかりませんでした")
    end
  end

  describe "表示" do
    it "返信の吹き出しに返信元の投稿者名と抜粋を出し、元のメッセージへのリンクにする" do
      reply = ProjectChat.create!(project: project, project_thread: thread_record, customer: poster, body: "確認しました", reply_to: original)

      sign_in third
      get business_project_thread_path(project, thread_record)

      quote = page.at_css("#post-project_chat-#{reply.id} .ba-bubble__quote")
      expect(quote["href"]).to eq business_project_thread_path(project, thread_record, anchor: "post-project_chat-#{original.id}")
      expect(quote["data-reply-jump"]).to eq original.id.to_s
      expect(quote.at_css(".ba-bubble__quote-author").text.strip).to eq "山田メンバー"
      excerpt = quote.at_css(".ba-bubble__quote-text").text
      expect(excerpt.length).to be <= 60
      expect(excerpt).to start_with("デザイン案を共有します。")
      expect(excerpt).not_to include("最後の文")
      # 返信していない投稿には引用を出さない。
      expect(page.at_css("#post-project_chat-#{original.id} .ba-bubble__quote")).to be_nil
    end

    it "各メッセージに返信ボタンがあり、返信先の名前と抜粋を持つ。JS なしで押すと入力欄に返信先が入る" do
      sign_in poster
      get business_project_thread_path(project, thread_record)

      button = page.at_css("#post-project_chat-#{original.id} .ba-bubble__reply")
      expect(button.text.strip).to eq "返信"
      expect(button["data-reply-author"]).to eq "山田メンバー"
      expect(page.at_css("[data-composer-reply]")["hidden"]).not_to be_nil

      get button["href"]
      expect(page.at_css("[data-composer-reply]")["hidden"]).to be_nil
      expect(page.at_css("[data-composer-reply-author]").text).to eq "山田メンバー"
      expect(page.at_css("input[name='project_chat[reply_to_id]']")["value"]).to eq original.id.to_s

      # 別スレッドの投稿 ID を指定しても返信先にしない。
      in_other_thread = ProjectChat.create!(project: project, project_thread: other_thread, customer: member, body: "別スレッド")
      get business_project_thread_path(project, thread_record, reply_to: in_other_thread.id)
      expect(page.at_css("input[name='project_chat[reply_to_id]']")["value"]).to be_blank
    end

    it "元のメッセージが削除されたら「元のメッセージは削除されました」と出し、返信は残す。削除済みの本文は引用に残らない" do
      reply = ProjectChat.create!(project: project, project_thread: thread_record, customer: poster, body: "確認しました", reply_to: original)
      original.destroy!

      sign_in third
      get business_project_thread_path(project, thread_record)

      bubble = page.at_css("#post-project_chat-#{reply.id}")
      expect(bubble.text).to include("確認しました")
      expect(bubble.at_css(".ba-bubble__quote--deleted").text.strip).to eq "元のメッセージは削除されました"
      expect(bubble.at_css("a.ba-bubble__quote")).to be_nil
      expect(response.body).not_to include("デザイン案を共有します。")
      expect(reply.reload.reply_to_id).to eq original.id
    end
  end

  describe "通知" do
    def notifications_for(chat)
      Notification.unscoped.where(project_chat_id: chat.id)
    end

    def notification_text(customer)
      sign_in customer
      get business_notifications_path
      page.css(".ba-notification__text p").first.text.strip
    end

    it "返信先の本人には既存の投稿通知1件を「返信しました」にし、ほかの参加者は通常の文面のまま" do
      sign_in poster
      post_reply(body: "確認しました", reply_to_id: original.id)
      reply = ProjectChat.order(:id).last

      expect(notifications_for(reply).pluck(:visited_id)).to match_array [owner.id, member.id, third.id]
      expect(reply.notification_kind_for(member)).to eq :reply
      expect(reply.notification_kind_for(third)).to eq :post
      expect(notification_text(member)).to eq "返信する人があなたのメッセージに返信しました"
      expect(page.at_css(".ba-notification__icon i")["class"]).to include("fa-reply")
      expect(notification_text(third)).to eq "返信する人がスレッドに投稿しました"
    end

    it "返信とメンション・@ALL が重なっても同じ人への通知は1件。文面は 返信 > メンション > 通常 の順で1つに決める" do
      sign_in poster
      body = "[@山田メンバー](customer:#{member.id}) [@佐藤メンバー](customer:#{third.id}) [@ALL](customer:all) 確認お願いします"
      post_reply(body: body, reply_to_id: original.id)
      reply = ProjectChat.order(:id).last

      expect(notifications_for(reply).group(:visited_id).count.values).to all(eq 1)
      expect(notifications_for(reply).count).to eq 3
      expect(notification_text(member)).to eq "返信する人があなたのメッセージに返信しました"
      expect(notification_text(third)).to eq "返信する人がスレッドであなたをメンションしました"
      expect(notification_text(owner)).to eq "返信する人がスレッドであなたをメンションしました"
    end

    it "自分のメッセージへの返信では、自分に通知しない" do
      mine = ProjectChat.create!(project: project, project_thread: thread_record, customer: poster, body: "自分の投稿")
      sign_in poster
      post_reply(body: "補足です", reply_to_id: mine.id)
      reply = ProjectChat.order(:id).last

      expect(notifications_for(reply).pluck(:visited_id)).not_to include(poster.id)
      expect(notifications_for(reply).count).to eq 3
    end

    it "返信先の人が送信時点で参加者でなければ通知しない(閲覧権限を維持)" do
      Business::Memberships::RevokeProjectAccess.call(project: project, customer: member, suspend: true, actor: owner)
      sign_in poster
      post_reply(body: "確認しました", reply_to_id: original.id)

      expect(notifications_for(ProjectChat.order(:id).last).pluck(:visited_id)).not_to include(member.id)
    end

    it "通知設定に従う(画面内オフは一覧に出さず、メールオフは送らない)。メールとPushは返信の文面になる" do
      BusinessNotificationSetting.create!(customer: third, email_enabled: false, in_app_enabled: false)
      sign_in poster

      expect { post_reply(body: "確認しました", reply_to_id: original.id) }
        .to have_enqueued_mail(BusinessProjectChatMailer, :thread_post_mail).exactly(2).times
      reply = ProjectChat.order(:id).last
      expect(notifications_for(reply).find_by(visited_id: third.id).hidden_in_app).to be true

      notification = notifications_for(reply).find_by(visited_id: member.id)
      mail = BusinessProjectChatMailer.with(notification_id: notification.id).thread_post_mail
      expect(mail.subject).to eq "プロジェクトのスレッドであなたのメッセージに返信がありました"
      expect(mail.body.encoded).to include("あなたのメッセージに返信しました")

      other_mail = BusinessProjectChatMailer.with(notification_id: notifications_for(reply).find_by(visited_id: owner.id).id).thread_post_mail
      expect(other_mail.subject).to eq "参加中のプロジェクトに新しいコメントが届きました！"

      payload = Business::WebPush::Payload.build(notification, recipient: member, unread_count: 1)
      expect(payload[:body]).to eq "返信する人があなたのメッセージに返信しました"
      expect(payload[:body]).not_to include("確認しました")
    end

    it "返信先が後から削除されたら、通知の文面は返信ではなくなる(削除済みの投稿を示さない)" do
      sign_in poster
      post_reply(body: "確認しました", reply_to_id: original.id)
      original.destroy!

      expect(notification_text(member)).to eq "返信する人がスレッドに投稿しました"
    end
  end
end
