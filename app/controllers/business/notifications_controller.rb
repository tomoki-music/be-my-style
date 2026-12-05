class Business::NotificationsController < ApplicationController
  layout "business"

  def index
    notifications =
      current_customer
      .passive_notifications
      .for_business
      .shown_in_app
      .includes(:visitor, :community, project: :community, project_chat: :project_thread, project_announcement: :project_thread)
      .order(created_at: :desc)
    # スレッド投稿・プライベートのプロジェクトの通知は、いま内部を閲覧できる場合だけ一覧に出す(退出・停止後に内部情報を見せない)。
    # 条件は通知ベル・未読数 API・ホーム画面アイコン・Web Push と同じ(Business::NotificationVisibility / UnreadNotificationCount)。
    visibility = Business::NotificationVisibility.new(current_customer)
    @notifications = notifications.select { |notification| visibility.viewable?(notification) }
    # スレッド投稿の通知のうち、自分がメンションされた投稿(通知は同じ1件のまま、文面だけ変える)。
    chat_ids = @notifications.select { |notification| notification.action == "project_message" }.filter_map(&:project_chat_id)
    @mentioned_chat_ids = ProjectChatMention.where(customer_id: current_customer.id, project_chat_id: chat_ids).pluck(:project_chat_id).to_set
    # 自分の投稿への返信(文面の優先は 返信 > メンション > 通常。ProjectChat#notification_kind_for と同じ)。
    replies = ProjectChat.where(id: chat_ids).where.not(reply_to_id: nil).pluck(:id, :reply_to_id)
    my_posts = ProjectChat.where(id: replies.map(&:last), customer_id: current_customer.id).pluck(:id).to_set
    @replied_chat_ids = replies.select { |_id, reply_to_id| my_posts.include?(reply_to_id) }.map(&:first).to_set

    # 一覧に出していない通知(music 側・閲覧できないプロジェクト)まで既読にしないよう、表示したものだけ既読にする。
    # 既読にする前の未読分は、この表示の間だけ「未読」として目印を付ける。
    @unread_ids = @notifications.reject(&:checked?).map(&:id).to_set
    Notification.unscoped.where(id: @unread_ids.to_a).update_all(checked: true) if @unread_ids.any?
  end

  # 未読数(Business::UnreadNotificationCount。通知ベル・ホーム画面アイコンと同じ。既読にはしない)。ブラウザに残さない。
  def unread_count
    response.headers["Cache-Control"] = "no-store"
    render json: { count: Business::UnreadNotificationCount.call(current_customer) }
  end
end
