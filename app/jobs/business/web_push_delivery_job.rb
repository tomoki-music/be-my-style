# NAKAMA の通知1件を Web Push で送る。中身は Business::WebPush::Deliver。
class Business::WebPushDeliveryJob < ApplicationJob
  queue_as :default

  def perform(notification_id)
    Business::WebPush::Deliver.call(notification_id)
  end
end
