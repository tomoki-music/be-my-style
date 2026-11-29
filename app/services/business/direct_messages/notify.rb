module Business
  module DirectMessages
    # 個別メッセージの受信を、相手に画面内の通知とメールで知らせる(既存の Business 通知設定に従う)。
    # メールは通知の保存がコミットされた後に登録し、送信時に会話がまだ有効か・設定・退会を確かめ直す。
    class Notify
      ACTION = "business_direct_message".freeze

      def self.call(message)
        new(message).call
      end

      def initialize(message)
        @message = message
        @conversation = message.conversation
        @sender = message.customer
        @recipient = @conversation.partner_for(@sender)
      end

      # 戻り値: 通知を作れたか
      def call
        notification = Notification.new(
          visitor: @sender,
          visited: @recipient,
          action: ACTION,
          hidden_in_app: !@recipient.business_in_app_notifications_enabled?
        )
        notification.deliver_direct_message_mail = @recipient.business_email_notifications_enabled?
        notification.save!
        true
      rescue ActiveRecord::RecordInvalid
        # 宛先が退会済み(Notification の検証で弾かれる)。
        false
      end
    end
  end
end
