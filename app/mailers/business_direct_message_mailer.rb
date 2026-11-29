# NAKAMA の個別メッセージの受信メール(Business::DirectMessages::Notify が作った通知1件につき1通)。
# 後から送るため引数は通知 ID だけにし、送信時に読み直す。本文はメールに載せず、会話の画面へ案内する
# (送信時点で会話が無効になっていたら送らない。宛先の退会・メール受信設定も送信時に確かめ直す)。
class BusinessDirectMessageMailer < ApplicationMailer
  # 送信元と経路は他の NAKAMA 通知と同じ(BusinessMail::SenderConfig.headers を mail に渡す)。
  default from: MailFrom.business

  def new_message_mail
    notification = Notification.unscoped.find_by(id: params[:notification_id], action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION)
    @recipient = notification&.visited
    @sender = notification&.visitor
    return if @recipient.nil? || @sender.nil?

    require_notifiable_customer(@recipient)
    conversation = BusinessDirectConversation.between(@recipient, @sender)
    return unless @recipient.business_email_notifications_enabled? && Business::DirectMessages::Policy.can_post?(conversation, @recipient)

    url_options = Rails.application.config.x.business_share_url_options
    @sender_name = @sender.notifiable? ? @sender.name : ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL
    @conversation_url = business_direct_message_url(conversation, **url_options)
    @settings_url = business_notification_setting_url(**url_options)
    mail(to: @recipient.email, subject: "【NAKAMA】#{@sender_name}さんから個別メッセージが届きました", **BusinessMail::SenderConfig.headers)
  end
end
