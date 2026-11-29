require "rails_helper"

# NAKAMA の Web Push: 端末ごとの購読の登録・解除、ログアウト・アカウント切替、Service Worker、通知作成後の送信の登録。
RSpec.describe "NAKAMA の Web Push の購読", type: :request do
  include ActiveJob::TestHelper

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:me) { create(:customer, name: "受け取る人", domain_name: "business") }
  let(:other) { create(:customer, name: "別の人", domain_name: "business") }
  let(:keys) { browser_push_keys }

  before { stub_business_web_push_env }

  def subscribe(endpoint = BusinessWebPushHelpers::APPLE_ENDPOINT)
    post business_push_subscription_path, params: { subscription: { endpoint: endpoint, keys: keys } }, as: :json
  end

  def settings_section
    get business_notification_setting_path
    Nokogiri::HTML(response.body).at_css("[data-app-badge-permission]")
  end

  describe "登録" do
    it "この端末の購読をログイン中の会員に登録し、通知設定ではオンとして表示する" do
      sign_in me
      subscribe

      expect(response).to have_http_status(:created)
      subscription = me.business_push_subscriptions.first
      expect(subscription).to have_attributes(endpoint: BusinessWebPushHelpers::APPLE_ENDPOINT, p256dh: keys[:p256dh], auth: keys[:auth])
      section = settings_section
      expect(section["data-push-registered"]).to eq "true"
      expect(section["data-push-public-key"]).to eq business_web_push_vapid.public_key
    end

    it "同じ端末をもう一度登録しても1件のまま、鍵を新しくする" do
      sign_in me
      subscribe
      new_keys = browser_push_keys
      post business_push_subscription_path, params: { subscription: { endpoint: BusinessWebPushHelpers::APPLE_ENDPOINT, keys: new_keys } }, as: :json

      expect(BusinessPushSubscription.count).to eq 1
      expect(BusinessPushSubscription.first.p256dh).to eq new_keys[:p256dh]
    end

    it "主要なブラウザの Push サービス以外の送信先は登録しない(サーバーから任意の URL へ送らない)" do
      sign_in me
      ["https://example.com/push", "http://web.push.apple.com/x", "https://push.apple.com.evil.example/x", "https://169.254.169.254/latest"].each do |endpoint|
        subscribe(endpoint)
        expect(response).to have_http_status(:unprocessable_entity), endpoint
      end
      expect(BusinessPushSubscription.count).to eq 0
    end

    it "VAPID の鍵が未設定なら登録しない" do
      stub_business_web_push_env(enabled: false)
      sign_in me
      subscribe

      expect(response).to have_http_status(:service_unavailable)
      expect(BusinessPushSubscription.count).to eq 0
      expect(settings_section["data-push-public-key"]).to eq ""
    end

    it "ログインしていなければ登録できない" do
      subscribe
      expect(response).to have_http_status(:unauthorized)
      expect(BusinessPushSubscription.count).to eq 0
    end
  end

  describe "解除・ログアウト・アカウント切替" do
    it "「この端末で受け取らない」で、自分のこの端末の購読だけを消す" do
      create_push_subscription(me, endpoint: BusinessWebPushHelpers::FCM_ENDPOINT)
      sign_in me
      subscribe

      delete business_push_subscription_path, params: { endpoint: BusinessWebPushHelpers::APPLE_ENDPOINT }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(me.business_push_subscriptions.pluck(:endpoint)).to eq [BusinessWebPushHelpers::FCM_ENDPOINT]
    end

    it "ログアウトすると、この端末の購読を外す(ほかの端末の購読は残す)" do
      create_push_subscription(me, endpoint: BusinessWebPushHelpers::FCM_ENDPOINT)
      sign_in me
      subscribe
      delete destroy_customer_session_path

      expect(me.business_push_subscriptions.pluck(:endpoint)).to eq [BusinessWebPushHelpers::FCM_ENDPOINT]
    end

    it "同じ端末で別のアカウントに切り替えると、前の人には届かず、新しい人がオンにするまで誰にも届かない" do
      sign_in me
      subscribe
      delete destroy_customer_session_path

      sign_in other
      expect(settings_section["data-push-registered"]).to eq "false"
      subscribe
      expect(BusinessPushSubscription.first.customer).to eq other
    end

    it "別の人の購読は消せない" do
      subscription = create_push_subscription(other)
      sign_in me
      delete business_push_subscription_path, params: { endpoint: subscription.endpoint }, as: :json

      expect(subscription.reload).to be_present
    end
  end

  describe "Service Worker" do
    it "ログインしなくても /business の範囲で読み込め、キャッシュさせない" do
      get business_service_worker_path

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq "application/javascript"
      expect(response.headers["Service-Worker-Allowed"]).to eq "/business"
      expect(response.headers["Cache-Control"]).to include("no-cache")
      expect(response.body).to include("addEventListener('push'", "showNotification", "setAppBadge", "notificationclick", "/business/notifications")
      expect(response.body).not_to include("addEventListener('fetch'")
    end
  end

  describe "通知を作ったとき" do
    it "購読している人への NAKAMA の通知だけ、送信のジョブを登録する" do
      create_push_subscription(me)

      expect { Notification.create!(visitor: other, visited: me, action: "follow") }
        .to have_enqueued_job(Business::WebPushDeliveryJob).exactly(1).times
      expect { Notification.create!(visitor: other, visited: me, action: "follow", hidden_in_app: true) }
        .not_to have_enqueued_job(Business::WebPushDeliveryJob)
      expect { Notification.create!(visitor: me, visited: other, action: "follow") }
        .not_to have_enqueued_job(Business::WebPushDeliveryJob)
      expect { Notification.create!(visitor: other, visited: me, action: "favorite", activity_id: nil) }
        .not_to have_enqueued_job(Business::WebPushDeliveryJob)
    end

    it "VAPID の鍵が未設定ならジョブを登録しない" do
      create_push_subscription(me)
      stub_business_web_push_env(enabled: false)

      expect { Notification.create!(visitor: other, visited: me, action: "follow") }
        .not_to have_enqueued_job(Business::WebPushDeliveryJob)
    end

    it "フォローの操作から、ジョブ経由で端末へ届く" do
      create_push_subscription(me)
      sent = stub_push_service
      sign_in other

      perform_enqueued_jobs(only: Business::WebPushDeliveryJob) do
        post business_customer_relationships_path(me)
      end
      expect(sent.size).to eq 1
      expect(sent.first[:host]).to eq "web.push.apple.com"
    end
  end

  it "退会すると購読を消し、届かなくなる" do
    create_push_subscription(me)
    Customers::Withdrawal::Execute.call(me)

    expect(BusinessPushSubscription.where(customer_id: me.id)).to be_empty
  end
end
