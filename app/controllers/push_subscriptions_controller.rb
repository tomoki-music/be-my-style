# この端末・ブラウザの Web Push の購読を、ログイン中の会員に登録・解除する(通知設定の画面から呼ぶ)。
# 同じ端末を別の会員が使っていた場合は、登録した会員に付け替える。ログアウト時は config/initializers/business_web_push.rb で外す。
class PushSubscriptionsController < ApplicationController
  def create
    return head :service_unavailable unless Business::WebPush::Config.enabled?

    previous = cookies.signed[subscription_model::COOKIE_NAME]
    subscription = subscription_model.transaction do
      record = register_device
      if previous.present? && previous != record.endpoint_digest
        owned_subscriptions.where(endpoint_digest: previous).delete_all
      end
      record
    end
    cookies.signed.permanent[subscription_model::COOKIE_NAME] = {
      value: subscription.endpoint_digest, httponly: true, same_site: :lax, secure: request.ssl?
    }
    render json: { subscribed: true }, status: :created
  rescue ActiveRecord::RecordInvalid
    render json: { subscribed: false }, status: :unprocessable_entity
  end

  def destroy
    current = cookies.signed[subscription_model::COOKIE_NAME]
    digest = params[:endpoint].present? ? subscription_model.digest(params[:endpoint]) : current
    owned_subscriptions.where(endpoint_digest: digest).delete_all if digest.present?
    cookies.delete(subscription_model::COOKIE_NAME) if digest == current
    head :no_content
  end

  private

  def register_device
    subscription_model.register!(
      customer: current_customer,
      endpoint: subscription_params[:endpoint],
      p256dh: subscription_params.dig(:keys, :p256dh),
      auth: subscription_params.dig(:keys, :auth),
      user_agent: request.user_agent,
      **preferences
    )
  end

  def owned_subscriptions
    subscription_model.where(customer_id: current_customer.id)
  end

  def preferences
    {}
  end

  def subscription_params
    params.require(:subscription).permit(:endpoint, keys: [:p256dh, :auth])
  end
end
