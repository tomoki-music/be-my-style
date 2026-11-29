# ホーム画面アイコンのバッジに付ける未読数(画面の body・未読数 API・Web Push で共通)。
# 通知ベルの未読(NAKAMA の通知・画面内に表示・未読)から、いま閲覧できないプロジェクトの通知を除く
# (閲覧できない通知は Web Push を送らないため、アイコンの数にも入れない)。
module Business
  class AppBadgeCount
    def self.call(customer)
      return 0 if customer.blank?

      unread = customer.passive_notifications.unscope(:order).for_business.shown_in_app.where(checked: false)
      total = unread.count
      return total if total.zero?

      candidates = unread.where.not(project_id: nil).pluck(:action, :project_id)
      return total if candidates.empty?

      projects = Project.where(id: candidates.map(&:last).uniq).index_by(&:id)
      visibility = NotificationVisibility.new(customer)
      hidden = candidates.count { |action, project_id| !visibility.viewable_for?(action, projects[project_id]) }
      total - hidden
    end
  end
end
