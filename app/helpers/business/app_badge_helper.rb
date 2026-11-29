module Business
  # ホーム画面に追加した NAKAMA のアイコンの未読バッジ(app/assets/javascripts/business/app_badge.js)に渡す値。
  # 件数は画面内の通知ベルと同じ(Business::HeaderHelper#business_unread_notification_count)。
  module AppBadgeHelper
    THEME_COLOR = "#2864D9".freeze

    # body の data 属性。ログインしていない(ログアウト後・アカウント切替中)は 0 にしてバッジを消す。
    # 画面を開き直したときに最新の件数を取り直す URL は、ログイン中だけ渡す。
    def business_app_badge_data
      return { nakama_app_badge: 0 } unless customer_signed_in?

      { nakama_app_badge: business_unread_notification_count, nakama_app_badge_url: unread_count_business_notifications_path }
    end

    # 通知設定の「この端末への通知」欄(business/push_subscription.js)に渡す値。公開鍵は秘密ではない(ブラウザの購読に使う)。
    def business_push_settings_data
      {
        app_badge_permission: true,
        push_public_key: Business::WebPush::Config.public_key.to_s,
        push_registered: business_push_registered_on_this_device?.to_s,
        push_subscription_url: business_push_subscription_path,
        service_worker_url: business_service_worker_path,
        service_worker_scope: business_root_path
      }
    end

    # この端末(cookie)の購読が、ログイン中の会員に登録されているか。別のアカウントの購読なら false。
    def business_push_registered_on_this_device?
      digest = cookies.signed[BusinessPushSubscription::COOKIE_NAME]
      digest.present? && current_customer.business_push_subscriptions.exists?(endpoint_digest: digest)
    end
  end
end
