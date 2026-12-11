# 案内メールの専用送信経路(MailDeliverySuppressions::SenderRoute)の架空の設定。値はすべてダミー。
module AnnouncementSenderRoute
  def announcement_route_settings(scope: "announcements")
    {
      "ANNOUNCEMENT_MAIL_SENDER_SCOPE" => scope,
      "ANNOUNCEMENT_SMTP_ADDRESS" => "sv00000.xserver.example",
      "ANNOUNCEMENT_SMTP_USER_NAME" => "info@be-my-style.jp",
      "ANNOUNCEMENT_SMTP_PASSWORD" => "dummy-smtp-password",
      "ANNOUNCEMENT_MAIL_RETURN_PATH" => "bounce@be-my-style.jp"
    }
  end

  # ENV を読む箇所(SenderRoute・InboxConfig・送信抑止)に値を渡す。指定しないキーは実際の ENV のまま。
  # 同じ例の中で何度呼んでも、前に渡した値は残る(後の値で上書き)。
  def stub_settings(values)
    @stubbed_settings = (@stubbed_settings || {}).merge(values)
    allow(ENV).to receive(:[]).and_call_original
    @stubbed_settings.each { |key, value| allow(ENV).to receive(:[]).with(key).and_return(value) }
  end
end

RSpec.configure do |config|
  config.include AnnouncementSenderRoute
end
