# ActionMailer の observer(config/initializers/mail_delivery_recorder.rb で登録)。
# 案内メール(KIND_HEADER 付き)が SMTP に受け付けられた後に、1通1行で MailDelivery を残す。
# 送信を止めたメール(perform_deliveries=false)にも mail gem は observer を呼ぶため、ここで除く。
# 記録に失敗しても送信の結果は変えない(例外を外へ出すと、送れたメールが「失敗」と記録されるため)。
module MailDeliveryRecorder
  KIND_HEADER = "X-BeMyStyle-Mail-Kind".freeze
  REF_HEADER = "X-BeMyStyle-Mail-Ref".freeze

  def self.delivered_email(message)
    return unless message.perform_deliveries

    kind = message.header[KIND_HEADER]&.value.to_s
    return if kind.blank?

    recipients = Array(message.to).reject(&:blank?)
    message_id = message.message_id.to_s
    # 案内メールは1通1宛先。複数宛先のメールは配送通知と1対1で照合できないため記録しない。
    return if recipients.size != 1 || message_id.blank?

    email = recipients.first.to_s.strip.downcase
    MailDelivery.create!(
      message_id: message_id,
      email_digest: MailDeliverySuppressions.email_digest(email),
      customer_id: Customer.where(email: email).pick(:id),
      kind: kind,
      mail_ref: message.header[REF_HEADER]&.value.to_s.presence || message_id,
      sent_at: Time.current
    )
  rescue StandardError => e
    # 宛先アドレスはログに出さない。
    Rails.logger.error("[MailDeliveryRecorder] 送信記録を残せませんでした #{e.class}")
  end
end
