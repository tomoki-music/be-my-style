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
  end
end
