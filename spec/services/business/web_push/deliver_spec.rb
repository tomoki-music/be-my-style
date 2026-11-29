require "rails_helper"

# NAKAMA の通知を Web Push で端末へ送る(送信時点の既読・通知設定・退会・閲覧権限で判断する)。
RSpec.describe Business::WebPush::Deliver do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:recipient) { create(:customer, name: "受け取る人", domain_name: "business") }
  let(:actor) { create(:customer, name: "操作した人", domain_name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business") }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "ひみつ企画") }

  before { stub_business_web_push_env }

  def follow_notification(**attrs)
    Notification.create!(visitor: actor, visited: recipient, action: "follow", **attrs)
  end

  it "購読している全ての端末へ、暗号化した通知と VAPID の署名を付けて送り、送った日時を残す" do
    apple = create_push_subscription(recipient)
    fcm = create_push_subscription(recipient, endpoint: BusinessWebPushHelpers::FCM_ENDPOINT)
    sent = stub_push_service
    notification = follow_notification

    expect(described_class.call(notification.id)).to eq 2
    expect(sent.map { |request| request[:host] }).to contain_exactly("web.push.apple.com", "fcm.googleapis.com")
    sent.each do |request|
      expect(request[:headers]["content-encoding"]).to eq ["aes128gcm"]
      expect(request[:headers]["authorization"].first).to start_with("vapid t=")
      expect(request[:headers]["ttl"]).to eq [1.day.to_i.to_s]
      expect(request[:body].b).not_to include("操作した人".b) # 本文は暗号化されている
    end
    expect([apple.reload, fcm.reload].map(&:last_delivered_at)).to all(be_present)
  end

  describe "中身" do
    it "通知一覧と同じ文面・通知一覧への URL・ベルと同じ未読件数を入れる" do
      follow_notification(hidden_in_app: true) # 画面内の通知をオフにしていた間の通知は件数に数えない
      follow_notification(checked: true)
      notification = follow_notification

      payload = Business::WebPush::Payload.build(notification, recipient: recipient, unread_count: 1)
      expect(payload).to include(title: "NAKAMA", body: "操作した人がフォローしました", url: "/business/notifications", badge_count: 1)

      captured = nil
      allow(WebPush).to receive(:payload_send) { |**args| captured = JSON.parse(args[:message]) }
      create_push_subscription(recipient)
      described_class.call(notification.id)
      expect(captured).to include("body" => "操作した人がフォローしました", "badge_count" => 1, "tag" => "nakama-notification-#{notification.id}")
    end

    it "個別メッセージはメッセージの本文を載せない" do
      notification = Notification.create!(visitor: actor, visited: recipient, action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION)

      payload = Business::WebPush::Payload.build(notification, recipient: recipient, unread_count: 1)
      expect(payload[:body]).to eq "操作した人から個別メッセージが届きました"
    end

    context "プライベートのプロジェクト・スレッド投稿の通知" do
      before { project.update!(visibility: :private) }

      let(:notification) do
        Notification.create!(visitor: actor, visited: recipient, action: "project_joined", project: project, community: community)
      end

      def participant!(value)
        allow_any_instance_of(Customer).to receive(:business_project_participant?).with(project).and_return(value)
      end

      it "送信時点で内部を閲覧できない人には、Push を送らない" do
        create_push_subscription(recipient)
        sent = stub_push_service
        participant!(false)

        expect(described_class.call(notification.id)).to eq 0
        expect(sent).to be_empty
      end

      it "閲覧できる人には、通知一覧と同じ文面で送る" do
        create_push_subscription(recipient)
        captured = nil
        allow(WebPush).to receive(:payload_send) { |**args| captured = JSON.parse(args[:message]) }
        participant!(true)

        expect(described_class.call(notification.id)).to eq 1
        expect(captured).to include("body" => "操作した人がプロジェクトに参加しました", "badge_count" => 1)
      end

      it "スレッドでメンションされた投稿は、メンションの文面にし、投稿の本文は載せない" do
        thread = ProjectThread.create!(project: project, customer: owner, title: "相談")
        chat = ProjectChat.create!(project: project, project_thread: thread, customer: actor, body: "ひみつの相談")
        ProjectChatMention.create!(project_chat: chat, customer: recipient)
        mention = Notification.create!(visitor: actor, visited: recipient, action: "project_message",
                                       project: project, community: community, project_chat: chat)

        payload = Business::WebPush::Payload.build(mention, recipient: recipient, unread_count: 1)
        expect(payload[:body]).to eq "操作した人がスレッドであなたをメンションしました"
        expect(payload.values.join).not_to include("ひみつの相談")
      end
    end
  end

  describe "アイコンの未読数(Business::UnreadNotificationCount)" do
    let(:listed_project) { Project.create!(community: community, customer: owner, title: "公開企画") }
    let(:thread) { ProjectThread.create!(project: listed_project, customer: owner, title: "相談") }
    let(:chat) { ProjectChat.create!(project: listed_project, project_thread: thread, customer: actor, body: "投稿") }

    before do
      project.update!(visibility: :private)
      follow_notification
      Notification.create!(visitor: actor, visited: recipient, action: "project_joined", project: listed_project, community: community)
      Notification.create!(visitor: actor, visited: recipient, action: "project_joined", project: project, community: community)
      Notification.create!(visitor: actor, visited: recipient, action: "project_message", project: listed_project, community: community, project_chat: chat)
    end

    it "閲覧できないプロジェクトの通知(プライベート・スレッド投稿)は数えない" do
      expect(described_class.call(Notification.unscoped.where(project_id: project.id).first.id)).to eq 0
      expect(Business::UnreadNotificationCount.call(recipient)).to eq 2
      expect(recipient.passive_notifications.for_business.shown_in_app.where(checked: false).count).to eq 4 # 除く前の件数
    end

    it "参加して閲覧できるようになれば数える。Push の未読数も同じ件数になる" do
      allow_any_instance_of(Customer).to receive(:business_project_participant?).and_return(true)
      expect(Business::UnreadNotificationCount.call(recipient)).to eq 4

      create_push_subscription(recipient)
      captured = nil
      allow(WebPush).to receive(:payload_send) { |**args| captured = JSON.parse(args[:message]) }
      described_class.call(follow_notification.id)
      expect(captured["badge_count"]).to eq 5
    end

    it "閲覧できない人への Push では、未読数にも閲覧できない通知を含めない" do
      allow_any_instance_of(Customer).to receive(:business_project_participant?).and_return(false)
      create_push_subscription(recipient)
      captured = nil
      allow(WebPush).to receive(:payload_send) { |**args| captured = JSON.parse(args[:message]) }

      described_class.call(follow_notification.id)
      expect(captured["badge_count"]).to eq 3
    end
  end

  describe "送らないとき" do
    before { create_push_subscription(recipient) }

    let!(:sent) { stub_push_service }

    it "VAPID の鍵が設定されていなければ送らない" do
      stub_business_web_push_env(enabled: false)
      expect(described_class.call(follow_notification.id)).to eq 0
      expect(sent).to be_empty
    end

    it "送信までに既読になった・画面内の通知をオフにしていた通知は送らない" do
      read = follow_notification
      read.update_columns(checked: true)
      hidden = follow_notification(hidden_in_app: true)

      expect(described_class.call(read.id)).to eq 0
      expect(described_class.call(hidden.id)).to eq 0
      expect(sent).to be_empty
    end

    it "NAKAMA の通知でなければ送らない(音楽側のコミュニティの参加申請など)" do
      music_community = create(:community, name: "MMM", owner: owner)
      notification = Notification.create!(visitor: actor, visited: recipient, action: "request", community: music_community)

      expect(described_class.call(notification.id)).to eq 0
      expect(sent).to be_empty
    end

    it "送信までに退会した人・削除された通知には送らない" do
      notification = follow_notification
      allow_any_instance_of(Customer).to receive(:notifiable?).and_return(false)
      expect(described_class.call(notification.id)).to eq 0
      expect(described_class.call(0)).to eq 0
      expect(sent).to be_empty
    end
  end

  describe "Push サービスの応答" do
    it "購読が無い(410・404)と返されたらその購読を消し、ほかの端末への送信は続ける" do
      gone = create_push_subscription(recipient)
      missing = create_push_subscription(recipient, endpoint: "https://web.push.apple.com/other")
      alive = create_push_subscription(recipient, endpoint: BusinessWebPushHelpers::FCM_ENDPOINT)
      stub_push_service(410, 404, 201)

      expect(described_class.call(follow_notification.id)).to eq 1
      expect(BusinessPushSubscription.where(id: [gone.id, missing.id])).to be_empty
      expect(alive.reload).to be_present
    end

    it "それ以外の失敗(鍵の不一致・混雑など)では購読を残し、endpoint はログに出さない" do
      subscription = create_push_subscription(recipient)
      stub_push_service(403)
      allow(Rails.logger).to receive(:warn)

      expect(described_class.call(follow_notification.id)).to eq 0
      expect(subscription.reload).to be_present
      expect(Rails.logger).to have_received(:warn).with(
        satisfy { |message| message.include?("Unauthorized") && message.include?("status=403") && !message.include?(subscription.endpoint) }
      )
    end
  end
end
