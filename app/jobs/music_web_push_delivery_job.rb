# ロック画面には個人名やメッセージ本文を出さない。
class MusicWebPushDeliveryJob < ApplicationJob
  queue_as :default

  MESSAGES = {
    "follow" => "新しいフォローがあります",
    "chat" => "個別メッセージが届きました",
    "group_chat" => "コミュニティに新しいメッセージがあります",
    "mention_dm" => "個別チャットでメンションされました",
    "mention_community" => "コミュニティでメンションされました",
    "mention_request" => "リクエストでメンションされました",
    "reply_dm" => "個別チャットで返信がありました",
    "reply_community" => "コミュニティで返信がありました",
    "request" => "コミュニティへの参加申請が届きました",
    "request_cancel" => "コミュニティへの参加申請が取り消されました",
    "accept" => "コミュニティへの参加が承認されました",
    "leave" => "コミュニティからの退出がありました",
    "favorite" => "活動報告にいいねが付きました",
    "comment" => "活動報告にコメントが届きました",
    "request-msg" => "リクエストにメッセージが届きました",
    "activity_for_follow" => "フォロー中の人が活動報告を投稿しました",
    "activity_for_community" => "コミュニティに新しい活動報告があります",
    "event_for_follow" => "フォロー中の人がイベントを企画しました",
    "event_for_community" => "コミュニティに新しいイベントがあります",
    "join_event" => "イベントに参加者が加わりました"
  }.freeze

  def self.supports?(action)
    MESSAGES.key?(action) || action.to_s.start_with?("reaction_")
  end

  def perform(notification_id)
    return unless Business::WebPush::Config.enabled?

    notification = Notification.music_unread.shown_in_app.find_by(id: notification_id)
    return unless notification && self.class.supports?(notification.action)

    recipient = notification.visited
    return unless recipient&.notifiable? && (recipient.music_user? || recipient.admin?)

    count = recipient.passive_notifications.music_unread.unscope(:order).count
    return if count.zero?

    body = MESSAGES.fetch(notification.action, "活動報告にリアクションが届きました")
    recipient.music_push_subscriptions.each do |subscription|
      payload = { body: body, badge_count: subscription.badge_enabled? ? count : 0 }
      WebPushSender.call(subscription, payload.to_json)
    end
  end
end
