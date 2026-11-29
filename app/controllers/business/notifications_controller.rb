class Business::NotificationsController < ApplicationController
  layout "business"

  def index

    @notifications =
      current_customer
      .passive_notifications
      .for_business
      .shown_in_app
      .includes(:visitor, :community, project: :community, project_chat: :project_thread)
      .order(created_at: :desc)
    @viewable_project_ids = viewable_project_ids(@notifications)
    # スレッド投稿の通知のうち、自分がメンションされた投稿(通知は同じ1件のまま、文面だけ変える)。
    chat_ids = @notifications.select { |notification| notification.action == "project_message" }.filter_map(&:project_chat_id)
    @mentioned_chat_ids = ProjectChatMention.where(customer_id: current_customer.id, project_chat_id: chat_ids).pluck(:project_chat_id).to_set

    # 一覧に出していない music 側の通知まで既読にしないよう、表示対象だけ既読にする。
    # 既読にする前の未読分は、この表示の間だけ「未読」として目印を付ける(既読化の対象・タイミングは従来どおり)。
    @unread_ids = @notifications.where(checked: false).pluck(:id).to_set
    @notifications.where(checked: false).update_all(checked: true)

  end

  # ホーム画面アイコンの未読数(Business::AppBadgeCount。既読にはしない)。ブラウザに残さない。
  def unread_count
    response.headers["Cache-Control"] = "no-store"
    render json: { count: Business::AppBadgeCount.call(current_customer) }
  end

  private

  # スレッド投稿の通知は、いまプロジェクト内部を閲覧できる場合だけ名前・リンクを出す(退出・停止後に内部情報を見せない)。
  # プライベートのプロジェクトの通知は、種類を問わず同じ条件にする(後からプライベートにした場合の過去の通知を含む)。
  def viewable_project_ids(notifications)
    projects = notifications.select { |notification| project_name_restricted?(notification) }.filter_map(&:project).uniq
    projects.select { |project| current_customer.business_project_participant?(project) }.map(&:id).to_set
  end

  def project_name_restricted?(notification)
    notification.action == "project_message" || notification.project&.visibility_private?
  end
  helper_method :project_name_restricted?
end
