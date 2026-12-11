# 宛先エラーが続いたアドレスへの案内メール配信停止の一覧と解除(MailDeliverySuppressions)。
class Admin::MailDeliverySuppressionsController < ApplicationController
  skip_before_action :authenticate_customer!
  skip_before_action :ensure_music_domain_access_for_public_routes!
  before_action :authenticate_admin!

  def index
    scope = MailDeliverySuppression.includes(:customer, :released_by_admin)
    scope = params[:status] == "released" ? scope.released.order(released_at: :desc) : scope.active.order(suppressed_at: :desc)
    @status = params[:status] == "released" ? "released" : "active"
    @suppressions = scope.page(params[:page]).per(50)
    @enforced = MailDeliverySuppressions.enforced?
    @sender_route = MailDeliverySuppressions::SenderRoute.new
    @inbox_cursors = MailDeliveryInboxCursor.order(:id).to_a
    # 照合できた(BeMyStyle が送った1通の Message-ID と宛先に一致した)最終失敗の通知。
    @recent_failures = MailDeliveryFailure.includes(mail_delivery: :customer).order(id: :desc).limit(30)
  end

  # 解除後は、解除時刻より後に送ったメールの失敗だけを次の停止判定に数える。
  def release
    suppression = MailDeliverySuppression.find(params[:id])
    if suppression.active?
      suppression.release!(current_admin)
      notice = "配信停止を解除しました。次の案内メールから送信されます。"
    else
      notice = "この配信停止はすでに解除されています。"
    end
    # 会員編集画面から解除したときは、その画面へ戻す。
    if params[:from] == "customer" && suppression.customer_id
      redirect_to edit_admin_customer_path(suppression.customer_id), notice: notice
    else
      redirect_to admin_mail_delivery_suppressions_path, notice: notice
    end
  end
end
