# 同じブラウザで両方のアプリを使う場合も、ログアウトした会員のこの端末だけを解除する。
Warden::Manager.before_logout do |user, auth, _opts|
  next unless user.is_a?(Customer)

  cookies = ActionDispatch::Request.new(auth.env).cookie_jar.signed
  [BusinessPushSubscription, MusicPushSubscription].each do |model|
    digest = cookies[model::COOKIE_NAME]
    model.where(customer_id: user.id, endpoint_digest: digest).delete_all if digest.present?
  rescue StandardError => e
    Rails.logger.warn("[#{model.name}] ログアウト時の購読解除に失敗 customer_id=#{user.id} #{e.class.name}")
  end
end
