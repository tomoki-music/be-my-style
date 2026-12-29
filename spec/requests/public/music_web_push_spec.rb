require "rails_helper"

RSpec.describe "BeMyStyle の Web Push", type: :request do
  include ActiveJob::TestHelper

  let(:me) { create(:customer, name: "受け取る人") }
  let(:other) { create(:customer, name: "通知した人") }
  let(:endpoint) { BusinessWebPushHelpers::APPLE_ENDPOINT }

  before do
    stub_business_web_push_env
    sign_in me
  end

  def subscribe(url = endpoint)
    post public_push_subscription_path, params: { subscription: { endpoint: url, keys: browser_push_keys } }, as: :json
  end

  it "ログイン前にも音楽専用の Service Worker を取得でき、購読は認証が必要" do
    sign_out me
    get public_service_worker_path
    expect(response.media_type).to eq "application/javascript"
    expect(response.headers["Cache-Control"]).to include("no-cache")
    expect(response.body).to include("BeMyStyle", "bemystyle-app-icon", "setAppBadge", "clearAppBadge", "showNotification", "/public/notifications")
    expect(response.body).not_to include("/business", "addEventListener('fetch'")
    subscribe
    expect(response).to have_http_status(:unauthorized)
  end

  it "自分のマイページと通知一覧に、端末の登録状態と /public/ の設定を表示する" do
    subscribe
    expect(response).to have_http_status(:created)
    subscribe
    expect(me.music_push_subscriptions.count).to eq 1
    [public_customer_path(me), public_notifications_path].each do |path|
      get path
      section = Nokogiri::HTML(response.body).at_css("[data-music-push]")
      expect(section["data-push-registered"]).to eq "true"
      expect(section["data-service-worker-scope"]).to eq "/public/"
      expect(section["data-service-worker-url"]).to eq "/public/sw.js"
      expect(section["data-push-public-key"]).to eq business_web_push_vapid.public_key
    end
    delete public_push_subscription_path, params: { endpoint: endpoint }, as: :json
    expect(me.music_push_subscriptions).to be_empty
  end

  it "VAPID がなければ従来の未読表示のみ。許可していない送信先を登録しない" do
    subscribe("https://example.test/other")
    expect(response).to have_http_status(:unprocessable_entity)
    stub_business_web_push_env(enabled: false)
    subscribe
    expect(response).to have_http_status(:service_unavailable)
    get public_notifications_path
    expect(response.body).to include("data-music-app-badge-toggle")
    expect(response.body).not_to include("data-music-push")
  end

  it "コミット後にチャットを送信し、バッジは音楽側のベルと同じ件数。オフでも通知は届く" do
    subscribe
    Notification.create!(visitor: other, visited: me, action: "event_for_community")
    Notification.create!(visitor: other, visited: me, action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION)
    payloads = []
    allow(WebPush).to receive(:payload_send) { |**args| payloads << JSON.parse(args[:message]) }
    perform_enqueued_jobs(only: MusicWebPushDeliveryJob) do
      me.create_notification_chat(other)
      patch public_push_subscription_path, params: { badge_enabled: false }, as: :json
      expect(response).to have_http_status(:no_content)
      me.create_notification_chat(other)
    end
    expect(payloads.map { |data| data["badge_count"] }).to eq [2, 0]
    expect(payloads.first["body"]).to eq "個別メッセージが届きました"
  end

  it "NAKAMA の申請・非表示・本人操作・既読・学習通知には送らず、再申請は新着として送る" do
    subscribe
    business = Domain.find_or_create_by!(name: "business")
    community = create(:community, owner: other, domain: business)
    expect do
      Notification.create!(visitor: other, visited: me, action: "request", community: community)
      Notification.create!(visitor: other, visited: me, action: "follow", hidden_in_app: true)
      Notification.create!(visitor: me, visited: me, action: "chat")
      Notification.create!(visitor: other, visited: me, action: "learning_reminder")
    end.not_to have_enqueued_job(MusicWebPushDeliveryJob)

    request = Notification.create!(visitor: other, visited: me, action: "request", checked: true)
    expect { request.update!(checked: false) }.to have_enqueued_job(MusicWebPushDeliveryJob).with(request.id)
    request.update!(checked: true)
    expect(WebPush).not_to receive(:payload_send)
    MusicWebPushDeliveryJob.perform_now(request.id)
  end

  it "両アプリを購読していても同じフォローを二重送信しない" do
    subscribe
    create_push_subscription(me, endpoint: BusinessWebPushHelpers::FCM_ENDPOINT)
    sent = stub_push_service
    perform_enqueued_jobs(only: [MusicWebPushDeliveryJob, Business::WebPushDeliveryJob]) do
      me.create_notification_follow(other)
      me.business_notification_follow(create(:customer))
    end
    expect(sent.pluck(:host)).to eq %w[web.push.apple.com fcm.googleapis.com]
  end

  it "失効した端末だけを外す。ログアウトでこの端末、退会で全端末を解除する" do
    subscribe
    MusicPushSubscription.register!(customer: me, endpoint: BusinessWebPushHelpers::FCM_ENDPOINT, **browser_push_keys)
    sent = stub_push_service(410, 201)
    perform_enqueued_jobs(only: MusicWebPushDeliveryJob) { me.create_notification_chat(other) }
    expect(sent.size).to eq 2
    expect(me.music_push_subscriptions.reload.size).to eq 1
    subscribe
    delete destroy_customer_session_path
    expect(me.music_push_subscriptions.reload.pluck(:endpoint)).not_to include(endpoint)
    Customers::Withdrawal::Execute.call(me.reload)
    expect(me.music_push_subscriptions.reload).to be_empty
  end
end
