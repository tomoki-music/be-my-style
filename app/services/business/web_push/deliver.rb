# NAKAMA の通知1件を、受け取る人の購読済みの端末へ Web Push で送る(Business::WebPushDeliveryJob から呼ぶ)。
# 送るかどうかは送信時点で判断する(キューに入った後の既読化・通知設定・退会・購読の解除を反映する)。
# - 画面内の通知をオフにしている(hidden_in_app)・既読・NAKAMA の通知でない・退会済みなら送らない
# - Push サービスが購読を「無い」と返したら(404/410)、その購読を消す
# - 1台への送信が失敗しても、ほかの端末への送信は続ける。endpoint・鍵はログに出さない
module Business
  module WebPush
    class Deliver
      TTL = 1.day.to_i
      TIMEOUT = 10
      LOG_TAG = "[Business::WebPush]".freeze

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

        payload = Payload.build(notification, recipient: recipient, unread_count: unread_count(recipient)).to_json
        subscriptions.count { |subscription| deliver(subscription, payload) }
      end

      private

      def deliverable?(notification)
        return false if notification.nil? || notification.checked? || notification.hidden_in_app?

        recipient = notification.visited
        return false if recipient.nil? || !recipient.notifiable?

        recipient.passive_notifications.unscope(:order).for_business.where(id: notification.id).exists?
      end

      # 画面内の通知ベルと同じ件数(Business::HeaderHelper#business_unread_notification_count)。
      def unread_count(recipient)
        recipient.passive_notifications.unscope(:order).for_business.shown_in_app.where(checked: false).count
      end

      def deliver(subscription, payload)
        ::WebPush.payload_send(
          message: payload,
          endpoint: subscription.endpoint,
          p256dh: subscription.p256dh,
          auth: subscription.auth,
          vapid: Config.vapid,
          ttl: TTL,
          urgency: "normal",
          open_timeout: TIMEOUT,
          read_timeout: TIMEOUT
        )
        subscription.update_column(:last_delivered_at, Time.current)
        true
      rescue ::WebPush::ExpiredSubscription, ::WebPush::InvalidSubscription => e
        subscription.destroy
        Rails.logger.info("#{LOG_TAG} 無効な購読を削除 subscription_id=#{subscription.id} customer_id=#{subscription.customer_id} #{e.class.name}")
        false
      rescue StandardError => e
        status = e.respond_to?(:response) ? e.response&.code : nil
        Rails.logger.warn("#{LOG_TAG} 送信失敗 subscription_id=#{subscription.id} customer_id=#{subscription.customer_id} #{e.class.name} status=#{status}")
        false
      end
    end
  end
end
