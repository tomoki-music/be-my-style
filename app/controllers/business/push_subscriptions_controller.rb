# この端末・ブラウザの Web Push の購読を、ログイン中の会員に登録・解除する(通知設定の画面から呼ぶ)。
# 同じ端末を別の会員が使っていた場合は、登録した会員に付け替える。ログアウト時は config/initializers/business_web_push.rb で外す。
class Business::PushSubscriptionsController < ApplicationController
  def create
    return head :service_unavailable unless Business::WebPush::Config.enabled?

    subscription = BusinessPushSubscription.register!(
      customer: current_customer,
      endpoint: subscription_params[:endpoint],
      p256dh: subscription_params.dig(:keys, :p256dh),
      auth: subscription_params.dig(:keys, :auth),
      user_agent: request.user_agent
    )
    cookies.signed.permanent[BusinessPushSubscription::COOKIE_NAME] = {
      value: subscription.endpoint_digest, httponly: true, same_site: :lax, secure: request.ssl?
    }
    render json: { subscribed: true }, status: :created
  rescue ActiveRecord::RecordInvalid
    render json: { subscribed: false }, status: :unprocessable_entity
  end

  def destroy
    digest = BusinessPushSubscription.digest(params[:endpoint])
    current_customer.business_push_subscriptions.where(endpoint_digest: digest).delete_all
    cookies.delete(BusinessPushSubscription::COOKIE_NAME)
    head :no_content
  end

  private

  def subscription_params
    params.require(:subscription).permit(:endpoint, keys: [:p256dh, :auth])
  end
end
