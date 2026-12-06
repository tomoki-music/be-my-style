class Public::NotificationsController < ApplicationController
  before_action :authenticate_customer!
  # ログインが切れた端末ではログイン画面へ送らず 0 件を返し、アイコンのバッジを消せるようにする(会員の情報は返さない)。
  skip_before_action :authenticate_customer!, :ensure_music_domain_access_for_public_routes!, only: :unread_count
  # NAKAMA だけの通知は音楽側の一覧に出さず、既読にもしない(NAKAMA の通知一覧で扱う。Notification.for_music)。
  def index
    @notifications = current_customer.passive_notifications.for_music.page(params[:page]).per(10)
    @notifications.where(checked: false).each do |notification|
      notification.update_attribute(:checked, true)
    end
  end

  # 通知ベルと同じ未読数(既読にはしない)。ホーム画面アイコンのバッジを、アプリに戻ったときなどに取り直す(music/app_badge.js)。
  def unread_count
    response.headers["Cache-Control"] = "no-store"
    render json: { count: customer_signed_in? ? helpers.music_unread_notification_count : 0 }
  end
end
