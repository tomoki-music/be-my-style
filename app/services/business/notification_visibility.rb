# NAKAMA の通知のうち、プロジェクトの内部を閲覧できる人にだけ中身を出すもの(スレッド投稿・プライベートのプロジェクト)の判定。
# 条件は通知一覧(Business::NotificationsController#viewable_project_ids)と同じで、判定する時点の参加状況で決める。
# Web Push(送らない)とホーム画面アイコンの未読数(数えない)で使う。プロジェクトごとの判定は1回だけ行う。
module Business
  class NotificationVisibility
    def initialize(customer)
      @customer = customer
      @viewable = {}
    end

    def self.restricted?(action, project)
      action == "project_message" || project&.visibility_private?
    end

    def viewable?(notification)
      viewable_for?(notification.action, notification.project)
    end

    def viewable_for?(action, project)
      return true unless self.class.restricted?(action, project)
      return false if project.nil?

      @viewable.fetch(project.id) { @viewable[project.id] = @customer.business_project_participant?(project) }
    end
  end
end
