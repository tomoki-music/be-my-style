# メールアドレスごとの案内メール配信停止。email_digest で一意(アドレスが変われば別の行 = 旧アドレスの失敗は引き継がない)。
# active:   停止中。案内メール(MailDeliverySuppressions::KINDS)を送らない
# released: 管理画面で解除済み。count_from(解除時刻)より前に送ったメールの失敗は、次の停止判定に数えない
class MailDeliverySuppression < ApplicationRecord
  enum status: { active: 0, released: 1 }

  belongs_to :customer, optional: true
  belongs_to :released_by_admin, class_name: "Admin", optional: true

  def self.active_for_email?(email)
    return false if email.blank?

    active.exists?(email_digest: MailDeliverySuppressions.email_digest(email))
  end

  def self.for_email(email)
    return nil if email.blank?

    find_by(email_digest: MailDeliverySuppressions.email_digest(email))
  end

  def release!(admin, now: Time.current)
    update!(status: :released, released_at: now, released_by_admin_id: admin&.id, count_from: now)
  end
end
