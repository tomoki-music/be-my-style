class Public::PushSubscriptionsController < PushSubscriptionsController
  before_action :check_badge_preference, only: [:create, :update]

  # 端末のバッジ設定だけを変える。別の会員や別の端末の購読を変更しない。
  def update
    digest = cookies.signed[MusicPushSubscription::COOKIE_NAME]
    subscription = owned_subscriptions.find_by!(endpoint_digest: digest)
    subscription.update!(badge_enabled: params.require(:badge_enabled))
    head :no_content
  end

  private

  def check_badge_preference
    return if action_name == "create" && !params.key?(:badge_enabled)
    return if [true, false].include?(params[:badge_enabled])

    head :unprocessable_entity
  end

  def subscription_model
    MusicPushSubscription
  end

  def preferences
    { badge_enabled: params.fetch(:badge_enabled, true) }
  end
end
