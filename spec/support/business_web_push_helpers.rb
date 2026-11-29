# NAKAMA の Web Push のテスト用。実際の Push サービスへは送らず、Net::HTTP の送信だけを差し替える
# (暗号化・VAPID の署名は web-push gem の本物の処理を通す)。
module BusinessWebPushHelpers
  APPLE_ENDPOINT = "https://web.push.apple.com/QGuQyavXutnMH9eGrvTs".freeze
  FCM_ENDPOINT = "https://fcm.googleapis.com/fcm/send/dummy-token".freeze

  def business_web_push_vapid
    @business_web_push_vapid ||= WebPush.generate_key
  end

  def stub_business_web_push_env(enabled: true)
    values = if enabled
               {
                 "BUSINESS_WEB_PUSH_VAPID_PUBLIC_KEY" => business_web_push_vapid.public_key,
                 "BUSINESS_WEB_PUSH_VAPID_PRIVATE_KEY" => business_web_push_vapid.private_key
               }
             else
               { "BUSINESS_WEB_PUSH_VAPID_PUBLIC_KEY" => nil, "BUSINESS_WEB_PUSH_VAPID_PRIVATE_KEY" => nil }
             end
    allow(ENV).to receive(:[]).and_call_original
    values.each { |key, value| allow(ENV).to receive(:[]).with(key).and_return(value) }
  end

  # ブラウザが作る購読と同じ形の鍵(P-256 の公開鍵と 16 バイトの auth)。
  def browser_push_keys
    key = OpenSSL::PKey::EC.generate("prime256v1")
    {
      p256dh: Base64.urlsafe_encode64(key.public_key.to_bn.to_s(2), padding: false),
      auth: Base64.urlsafe_encode64(SecureRandom.random_bytes(16), padding: false)
    }
  end

  def create_push_subscription(customer, endpoint: APPLE_ENDPOINT)
    BusinessPushSubscription.register!(customer: customer, endpoint: endpoint, **browser_push_keys)
  end

  # 送信を記録し、responses を順に返す(足りなければ 201)。
  def stub_push_service(*responses)
    sent = []
    queue = responses.dup
    allow_any_instance_of(Net::HTTP).to receive(:request) do |http, request|
      sent << { host: http.address, path: request.path, headers: request.to_hash, body: request.body }
      code = queue.shift || 201
      Net::HTTPResponse::CODE_TO_OBJ.fetch(code.to_s).new("1.1", code.to_s, "stub").tap do |response|
        response.instance_variable_set(:@read, true)
        response.instance_variable_set(:@body, "")
      end
    end
    sent
  end
end

RSpec.configure do |config|
  config.include BusinessWebPushHelpers
end
