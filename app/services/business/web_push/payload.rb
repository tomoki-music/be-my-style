# Web Push で端末に送る中身(Service Worker の /business/sw.js が通知として表示し、ホーム画面アイコンのバッジに使う)。
# - 文面は通知一覧と同じ書き方。投稿・メッセージの本文は載せない(ロック画面に出るため)。
# - 閲覧できないプロジェクトの通知(スレッド投稿・プライベートのプロジェクト)は、送信時点で閲覧できる人にだけ名前を出す。
# - タップ先は通知一覧(開くと既読になり、バッジも消える)。
module Business
  module WebPush
    class Payload
      GENERIC_TEXT = "新しい通知があります".freeze
      TEXTS = {
        "like" => "%{name}があなたの投稿にいいねしました",
        "message" => "%{name}があなたの投稿にコメントしました",
        "follow" => "%{name}がフォローしました",
        "request" => "%{name}があなたのコミュニティへ参加申請しました",
        "accept" => "%{name}があなたのコミュニティ参加申請を受理しました",
        "project_created" => "%{name}が所属コミュニティで新しいプロジェクトを作成しました",
        "project_joined" => "%{name}がプロジェクトに参加しました",
        "project_request" => "%{name}があなたの管理するプロジェクトへ参加申請しました",
        "project_accept" => "%{name}がプロジェクトへの参加申請を承認しました",
        Notification::BUSINESS_DIRECT_MESSAGE_ACTION => "%{name}から個別メッセージが届きました"
      }.freeze

      def self.build(notification, recipient:, unread_count:)
        new(notification, recipient, unread_count).build
      end

      def initialize(notification, recipient, unread_count)
        @notification = notification
        @recipient = recipient
        @unread_count = unread_count
      end

      def build
        url_helpers = Rails.application.routes.url_helpers
        {
          title: "NAKAMA",
          body: body,
          url: url_helpers.business_notifications_path,
          tag: "nakama-notification-#{@notification.id}",
          icon: ActionController::Base.helpers.asset_path("business/nakama-app-icon-192.png"),
          badge_count: @unread_count
        }
      end

      # 閲覧できるかは通知一覧(Business::NotificationsController#viewable_project_ids)と同じ条件で、送信時点で判断する。
      def viewable?
        project = @notification.project
        restricted = @notification.action == "project_message" || project&.visibility_private?
        return true unless restricted

        project.present? && @recipient.business_project_participant?(project)
      end

      private

      def body
        return GENERIC_TEXT unless viewable?
        return project_message_text if @notification.action == "project_message"

        template = TEXTS[@notification.action]
        template ? format(template, name: visitor_name) : GENERIC_TEXT
      end

      def project_message_text
        chat = @notification.project_chat
        return format("%{name}がプロジェクトにコメントしました", name: visitor_name) unless chat&.project_thread

        mentioned = chat.mentions.exists?(customer_id: @recipient.id)
        format(mentioned ? "%{name}がスレッドであなたをメンションしました" : "%{name}がスレッドに投稿しました", name: visitor_name)
      end

      def visitor_name
        visitor = @notification.visitor
        return ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL if visitor.nil? || !visitor.notifiable?

        visitor.name
      end
    end
  end
end
