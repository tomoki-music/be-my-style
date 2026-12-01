# NAKAMA の通知のうち、プロジェクトの内部を閲覧できる人にだけ中身を出すもの(スレッド投稿・スレッドの案内・プライベートのプロジェクト)の判定。
# 通知ベル・通知一覧・未読数 API・ホーム画面アイコン・Web Push で同じ条件を使い、判定する時点の参加状況で決める。
# 閲覧できない通知は一覧に出さず、未読数に数えず、Web Push も送らない。プロジェクトごとの判定は1回だけ行う。
module Business
  class NotificationVisibility
    def initialize(customer)
      @customer = customer
      @viewable = {}
    end

    INTERNAL_ACTIONS = ["project_message", Notification::BUSINESS_PROJECT_ANNOUNCEMENT_ACTION].freeze

    def self.restricted?(action, project)
      INTERNAL_ACTIONS.include?(action) || project&.visibility_private?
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
