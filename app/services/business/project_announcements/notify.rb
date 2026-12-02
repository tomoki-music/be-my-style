module Business
  module ProjectAnnouncements
    # 案内(ProjectAnnouncement)を、プロジェクトの参加者へ画面内の通知・メール・Web Push で知らせる。
    # 宛先はスレッド投稿の通知と同じ Project#thread_post_notification_recipients(作成者本人は除く)。
    # 画面内の通知・メールは本人の通知設定に従い、Web Push は画面内に出す通知だけ(Notification の after_create_commit)。
    #
    # 同じ案内・同じ宛先の通知は1件だけ((project_announcement_id, visited_id) の一意制約)。
    # 再実行・同時実行では先に保存できた1回だけが通知を作り、メールはその通知の保存がコミットされた後に登録する。
    #
    # 戻り値: 新しく通知した会員の配列
    class Notify
      ACTION = Notification::BUSINESS_PROJECT_ANNOUNCEMENT_ACTION

      def self.call(announcement)
        new(announcement).call
      end

      def initialize(announcement)
        @announcement = announcement
        @project = announcement.project
        @sender = announcement.customer
      end

      def call
        return [] unless @announcement.persisted? && @sender && @announcement.project_thread_id

        @project.thread_post_notification_recipients(except: @sender).select { |customer| create_notification(customer) }
      end

      private

      def create_notification(customer)
        notification = Notification.new(
          visitor: @sender,
          visited: customer,
          action: ACTION,
          community_id: @project.community_id,
          project_id: @project.id,
          project_announcement_id: @announcement.id,
          hidden_in_app: !customer.business_in_app_notifications_enabled?
        )
        notification.deliver_project_announcement_mail = customer.business_email_notifications_enabled?
        Notification.transaction(requires_new: true) { notification.save! }
        true
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
        false
      end
    end
  end
end
