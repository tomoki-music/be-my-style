class ApplicationMailer < ActionMailer::Base
  default from: '管理人より<from@example.com>'
  layout 'mailer'

  # 音楽側の会員向けメールだけ true にする(MusicMail::SenderConfig で info@be-my-style.jp + XServer に切り替わる)。
  class_attribute :music_sender, instance_writer: false, default: false

  after_action :cancel_delivery_unless_customers_notifiable
  after_action :apply_announcement_mail_suppression

  private

  # 音楽側の Mailer から NAKAMA のメールを送るとき(CustomerMailer#business_mail)に呼ぶ。
  def skip_music_sender!
    @skip_music_sender = true
  end

  # 配信停止の対象になる案内メール(MailDeliverySuppressions::KINDS)だと印を付ける。1通 = 1宛先のメール用。
  # ref は論理的に同じ1通を表す値(同じ案内の再試行は同じ ref にし、失敗を二重に数えない)。
  # 停止中かどうかはメール本文を作った直後(= 実際の配信の直前)に判定するため、予約済み・再実行のメールにも効く。
  def track_announcement_mail(kind:, ref:)
    raise ArgumentError, "unknown announcement kind: #{kind}" unless MailDeliverySuppressions::KIND_LABELS.key?(kind)

    @announcement_mail = { kind: kind, ref: "#{kind}/#{ref}" }
  end

  # 案内メールだけは、段階の設定(SenderRoute)に応じて XServer 経由・MAIL FROM=専用受信箱で送る。
  # track_announcement_mail は mail より前に呼ぶ(後に呼ぶと従来の経路になる)。
  # SenderRoute の対象外(未設定時など)の案内メールは、他の音楽側のメールと同じ経路になる。
  def mail(headers = {}, &block)
    route = MailDeliverySuppressions::SenderRoute.new if @announcement_mail
    kind = @announcement_mail&.dig(:kind)
    # 案内メールを SenderRoute で送れるときは音楽側の設定を見ない(cron の締め切りリマインドが BUSINESS_SMTP_* を持たないため)。
    via_route = route&.route_for(kind) == "xserver"
    headers = headers.merge(MusicMail::SenderConfig.mail_options) if music_sender && !@skip_music_sender && !via_route
    return super(headers, &block) unless @announcement_mail

    message = super(headers.merge(route.mail_options(kind)), &block)
    envelope_from = route.envelope_from(kind)
    message.smtp_envelope_from = envelope_from if envelope_from
    message
  end

  def apply_announcement_mail_suppression
    return if @announcement_mail.nil?

    headers[MailDeliverySuppressions::KIND_HEADER] = @announcement_mail[:kind]
    headers[MailDeliverySuppressions::REF_HEADER] = @announcement_mail[:ref]
    # 配送通知と照合する Message-ID。送信サーバーのホスト名ではなく、BeMyStyle のドメインで作る。
    headers["Message-ID"] = "<#{SecureRandom.uuid}@#{MailDeliverySuppressions::MESSAGE_ID_DOMAIN}>"
    return unless Array(message.to).any? { |address| MailDeliverySuppressions.reached?(address) }

    unless MailDeliverySuppressions.enforced?
      # 記録のみモード: 送信はそのまま行い、止める対象だったことだけを残す。
      Rails.logger.info(
        "[MailDelivery] 記録のみ: 停止条件に達した宛先へ送信します mailer=#{self.class.name} action=#{action_name} " \
        "kind=#{@announcement_mail[:kind]}"
      )
      return
    end

    message.perform_deliveries = false
    # 宛先アドレスは個人情報のためログに出さない。
    Rails.logger.info(
      "[MailDelivery] 宛先エラーが続いたため配信停止中のアドレスには送りません " \
      "mailer=#{self.class.name} action=#{action_name} kind=#{@announcement_mail[:kind]}"
    )
  end

  # このメールを送るために「退会していない」必要がある会員(宛先の会員、学習の先生など)を登録する。
  # 判定はメール本文を作った直後(= 実際の配信の直前)に DB から読み直して行う。deliver_later で
  # 退会前に予約されたメールや、失敗後に再実行されたメールも、その時点で退会済みなら送らない。
  # 1通 = 1宛先のメール用。複数の宛先をまとめるメールは、宛先を選ぶときに Customer.notifiable で絞る。
  def require_notifiable_customer(customer)
    (@required_notifiable_customer_ids ||= []) << customer&.id
  end

  def cancel_delivery_unless_customers_notifiable
    ids = @required_notifiable_customer_ids
    return if ids.blank?

    unique_ids = ids.uniq
    return if unique_ids.none?(&:nil?) && Customer.notifiable.where(id: unique_ids).count == unique_ids.size

    message.perform_deliveries = false
    # 宛先アドレスは個人情報のためログに出さない(会員 ID のみ)。
    Rails.logger.info(
      "[MailDelivery] 退会済み・存在しない会員宛てのため送信しません " \
      "mailer=#{self.class.name} action=#{action_name} customer_ids=#{unique_ids.compact.join(',')}"
    )
  end
end
