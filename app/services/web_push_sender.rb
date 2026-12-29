# アプリごとの文面・配信条件の判定後、登録済みの1端末へ送信する。
class WebPushSender
  TTL = 1.day.to_i
  TIMEOUT = 10

  def self.call(subscription, payload)
    ::WebPush.payload_send(
      message: payload,
      endpoint: subscription.endpoint,
      p256dh: subscription.p256dh,
      auth: subscription.auth,
      vapid: Business::WebPush::Config.vapid,
      ttl: TTL,
      urgency: "normal",
      open_timeout: TIMEOUT,
      read_timeout: TIMEOUT
    )
    subscription.update_column(:last_delivered_at, Time.current)
    true
  rescue ::WebPush::ExpiredSubscription, ::WebPush::InvalidSubscription => e
    subscription.destroy
    Rails.logger.info("[#{subscription.class.name}] 無効な購読を削除 subscription_id=#{subscription.id} customer_id=#{subscription.customer_id} #{e.class.name}")
    false
  rescue StandardError => e
    status = e.respond_to?(:response) ? e.response&.code : nil
    Rails.logger.warn("[#{subscription.class.name}] 送信失敗 subscription_id=#{subscription.id} customer_id=#{subscription.customer_id} #{e.class.name} status=#{status}")
    false
  end
end
