# 配送通知(RFC 3464 の multipart/report; report-type=delivery-status)のサンプルを作る。
# 宛先は予約済みドメイン(example.com / example.net)の架空アドレスだけを使う。
module DeliveryStatusNotifications
  # 送信抑止を有効にした状態(本番で明示的に有効化したとき)にする。既定は「記録のみ」。
  def enforce_mail_delivery_suppression!
    allow(MailDeliverySuppressions).to receive(:enforced?).and_return(true)
  end

  # 別々の3通の案内が宛先側の理由(5.1.1)で最終失敗した状態を、実際の取り込み(DsnIngestor)で作る。
  def reach_suppression_by_three_failures!(email)
    3.times do |index|
      message_id = "reached-#{index}-#{SecureRandom.hex(4)}@be-my-style.com"
      MailDelivery.create!(message_id: message_id, email_digest: MailDeliverySuppressions.email_digest(email),
                           kind: "bulk_mail", mail_ref: "bulk_mail/reached-#{index}-#{SecureRandom.hex(2)}", sent_at: 1.hour.ago)
      MailDeliverySuppressions::DsnIngestor.call(build_dsn(message_id: message_id, recipient: email))
    end
    raise "停止条件に達していません" unless MailDeliverySuppressions.reached?(email)
  end

  # message_id: 返送された元メールの Message-ID(<> なし)
  # recipient:  通知に書かれる宛先(Final-Recipient)
  def build_dsn(message_id:, recipient:, action: "failed", status: "5.1.1", arrival: Time.current,
                dsn_id: SecureRandom.uuid, original_subject: "【BeMyStyle】お知らせ")
    boundary = "dsn-boundary-#{SecureRandom.hex(4)}"
    <<~EML.gsub("\n", "\r\n")
      Return-Path: <>
      From: Mail Delivery Subsystem <mailer-daemon@example.net>
      To: sender@example.com
      Subject: Delivery Status Notification (Failure)
      Message-ID: <#{dsn_id}@mx.example.net>
      Date: #{arrival.rfc2822}
      MIME-Version: 1.0
      Content-Type: multipart/report; report-type=delivery-status; boundary="#{boundary}"

      --#{boundary}
      Content-Type: text/plain; charset=UTF-8

      This is an automatically generated delivery notification.

      --#{boundary}
      Content-Type: message/delivery-status

      Reporting-MTA: dns; mx.example.net
      Arrival-Date: #{arrival.rfc2822}

      Final-Recipient: rfc822; #{recipient}
      Action: #{action}
      #{status ? "Status: #{status}" : "X-Status-Missing: yes"}
      Diagnostic-Code: smtp; 550 #{status} The email account that you tried to reach does not exist.
      Last-Attempt-Date: #{arrival.rfc2822}

      --#{boundary}
      Content-Type: text/rfc822-headers

      From: BeMyStyle <sender@example.com>
      To: #{recipient}
      Subject: #{original_subject}
      Message-ID: <#{message_id}>
      Date: #{arrival.rfc2822}

      --#{boundary}--
    EML
  end
end

RSpec.configure do |config|
  config.include DeliveryStatusNotifications
end
