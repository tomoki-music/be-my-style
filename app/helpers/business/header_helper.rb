module Business
  module HeaderHelper
    UNREAD_BADGE_MAX = 99
    # NAKAMA の画面の説明文(meta description / og:description)。
    NAKAMA_PAGE_DESCRIPTION = "コミュニティでつながり、プロジェクトで形にする。NAKAMAは、仲間との活動を育てるビジネスプラットフォームです。".freeze

    # 1画面の中で通知ベルとホーム画面アイコンのバッジ(AppBadgeHelper)の両方が使うため、ログイン中の本人の分は1回だけ数える。
    def business_unread_notification_count(customer = current_customer)
      return 0 if customer.blank?
      return @business_unread_notification_count ||= count_business_unread_notifications(customer) if customer == current_customer

      count_business_unread_notifications(customer)
    end

    def count_business_unread_notifications(customer)
      customer.passive_notifications.for_business.shown_in_app.where(checked: false).count
    end

    def business_unread_badge_label(count)
      count > UNREAD_BADGE_MAX ? "#{UNREAD_BADGE_MAX}+" : count.to_s
    end

    # プロフィール画像があればそれを、未ログイン・未設定・退会済みなら汎用のユーザーアイコンを出す。
    def business_account_icon(customer)
      if customer.present? && !customer_withdrawn?(customer) && customer.profile_image.attached?
        positioned_image_tag customer, :profile_image, class: "business-account-menu__avatar", alt: ""
      else
        tag.i(class: "fa-solid fa-circle-user business-account-menu__generic-icon", "aria-hidden": "true")
      end
    end
  end
end
