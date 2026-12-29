# NAKAMA の通知1件を、受け取る人の購読済みの端末へ Web Push で送る(Business::WebPushDeliveryJob から呼ぶ)。
# 送るかどうかは送信時点で判断する(キューに入った後の既読化・通知設定・退会・購読の解除を反映する)。
# - 画面内の通知をオフにしている(hidden_in_app)・既読・NAKAMA の通知でない・退会済みなら送らない
# - スレッド投稿・プライベートのプロジェクトの通知は、送信時点で内部を閲覧できなければ送らない(Business::NotificationVisibility)
# - Push サービスが購読を「無い」と返したら(404/410)、その購読を消す
# - 1台への送信が失敗しても、ほかの端末への送信は続ける。endpoint・鍵はログに出さない
module Business
  module WebPush
    class Deliver
      def self.call(notification_id)
        new(notification_id).call
      end

      def initialize(notification_id)
        @notification_id = notification_id
      end

      # 戻り値: 送れた端末の数
      def call
        return 0 unless Config.enabled?

        notification = Notification.unscoped.find_by(id: @notification_id)
        return 0 unless deliverable?(notification)

        recipient = notification.visited
        subscriptions = recipient.business_push_subscriptions.to_a
        return 0 if subscriptions.empty?

        payload = Payload.build(notification, recipient: recipient, unread_count: Business::UnreadNotificationCount.call(recipient)).to_json
        subscriptions.count { |subscription| WebPushSender.call(subscription, payload) }
      end

      private

      def deliverable?(notification)
        return false if notification.nil? || notification.checked? || notification.hidden_in_app?

        recipient = notification.visited
        return false if recipient.nil? || !recipient.notifiable?

        return false unless recipient.passive_notifications.unscope(:order).for_business.where(id: notification.id).exists?

        Business::NotificationVisibility.new(recipient).viewable?(notification)
      end
    end
  end
end
