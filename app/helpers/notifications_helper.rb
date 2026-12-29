module NotificationsHelper
  # 音楽側の通知ベルの未読(NAKAMA だけの通知は数えない。Notification.for_music)。
  def unchecked_notifications
    if current_customer.present?
      current_customer.passive_notifications.music_unread
    end
  end

  # 音楽側の通知ベルとホーム画面アイコンのバッジ(app/assets/javascripts/music/app_badge.js)で共通の未読数。
  def music_unread_notification_count
    return 0 unless current_customer.present?

    @music_unread_notification_count ||= unchecked_notifications.unscope(:order).count
  end

  # 音楽側の画面の body に付ける値。ログアウト中(アカウント切替中を含む)は 0 にしてバッジを消し、取り直し用の URL も渡さない。
  # owner は「アイコンに未読件数を表示」の設定を端末内でログイン会員ごとに分けるための鍵。
  def music_app_badge_data
    return { music_app_badge: 0 } unless customer_signed_in?

    {
      music_app_badge: music_unread_notification_count,
      music_app_badge_url: unread_count_public_notifications_path,
      music_app_badge_owner: current_customer.id
    }
  end

  def music_push_settings_data
    digest = cookies.signed[MusicPushSubscription::COOKIE_NAME]
    registered = digest.present? && current_customer.music_push_subscriptions.exists?(endpoint_digest: digest)
    {
      music_push: true,
      push_public_key: Business::WebPush::Config.public_key,
      push_registered: registered.to_s,
      push_subscription_url: public_push_subscription_path,
      service_worker_url: public_service_worker_path,
      service_worker_scope: File.dirname(public_service_worker_path) + "/"
    }
  end

  def business_notification_path(notification)
    case notification.action
    when "like", "message"
      business_post_path(notification.post_id) if notification.post_id.present?
    # 参加申請は、承認できる人に届く通知なので、承認・却下できるメンバー管理の承認待ち欄へ直接案内する。
    when "request"
      business_permits_path(notification.community_id, anchor: "join-requests") if notification.community_id.present?
    when "accept"
      business_community_path(notification.community_id) if notification.community_id.present?
    when "follow"
      business_customer_path(notification.visitor_id) if notification.visitor_id.present?
    when "project_message"
      chat = notification.project_chat
      if chat&.project_thread_id
        business_project_thread_path(chat.project_id, chat.project_thread_id, anchor: "post-project_chat-#{chat.id}")
      elsif notification.project_id.present?
        business_project_path(notification.project_id)
      end
    # 案内先のスレッドへ。スレッドが削除されていたら、そのプロジェクトのスレッド一覧へ(閲覧できるかは遷移先で確かめる)。
    when Notification::BUSINESS_PROJECT_ANNOUNCEMENT_ACTION
      thread_id = notification.project_announcement&.project_thread_id
      if notification.project_id.blank?
        nil
      elsif thread_id
        business_project_thread_path(notification.project_id, thread_id)
      else
        business_project_threads_path(notification.project_id)
      end
    when Notification::BUSINESS_DIRECT_MESSAGE_ACTION
      # 会話は2人の組につき1つなので、送った人との会話へ案内する(無ければメッセージ一覧)。
      conversation = notification.visitor && notification.visited && BusinessDirectConversation.between(notification.visited, notification.visitor)
      conversation ? business_direct_message_path(conversation) : business_direct_messages_path
    when "project_request"
      members_business_project_path(notification.project_id, anchor: "join-requests") if notification.project_id.present?
    when *Notification::BUSINESS_PROJECT_ACTIONS
      business_project_path(notification.project_id) if notification.project_id.present?
    end
  end
end
