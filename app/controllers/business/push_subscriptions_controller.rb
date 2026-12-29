class Business::PushSubscriptionsController < PushSubscriptionsController
  private

  def subscription_model
    BusinessPushSubscription
  end
end
