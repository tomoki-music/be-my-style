# ログアウトしたら、この端末(BusinessPushSubscription::COOKIE_NAME の cookie で識別)の NAKAMA の Web Push の購読を外す。
# 同じ端末で別のアカウントに切り替えたとき、前の人の通知が届かないようにする。音楽側の画面からのログアウトも同じ。
Warden::Manager.before_logout do |user, auth, _opts|
  next unless user.is_a?(Customer)

  digest = ActionDispatch::Request.new(auth.env).cookie_jar.signed[BusinessPushSubscription::COOKIE_NAME]
  BusinessPushSubscription.where(customer_id: user.id, endpoint_digest: digest).delete_all if digest.present?
rescue StandardError => e
  Rails.logger.warn("[Business::WebPush] ログアウト時の購読解除に失敗 customer_id=#{user&.id} #{e.class.name}")
end
