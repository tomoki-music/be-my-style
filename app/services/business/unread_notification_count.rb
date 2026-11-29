# NAKAMA の未読通知の数。通知ベル・未読数 API・ホーム画面アイコンのバッジ・Web Push の未読数で共通に使う。
# NAKAMA の通知・画面内に表示・未読のうち、いま閲覧できないプロジェクトの通知(Business::NotificationVisibility)は除く
# (通知一覧にも出さず、Web Push も送らないため、どの数にも入れない)。
module Business
  class UnreadNotificationCount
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
