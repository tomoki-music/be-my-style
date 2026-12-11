module MailDeliverySuppressions
  # 1つのアドレス(email_digest)について、直近 WINDOW 以内に別々の THRESHOLD 通が最終失敗していれば配信停止にする。
  # 解除済みのアドレスは、解除時刻(count_from)より後に送ったメールの失敗だけを数える
  # (解除しただけで過去の同じ失敗により再び止まらないように)。
  class Evaluator
    def self.call(email_digest, now: Time.current)
      new(email_digest, now: now).call
    end

    def initialize(email_digest, now: Time.current)
      @email_digest = email_digest
      @now = now
    end

    def call
      suppression = MailDeliverySuppression.find_by(email_digest: @email_digest)
      failures = counted_failures(suppression).to_a
      return suppression if failures.size < THRESHOLD

      latest = failures.max_by(&:failed_at)
      if suppression&.active?
        # 停止中に届いた通知は、最終失敗日時と件数の表示だけ更新する。
        suppression.update!(failure_count: failures.size, last_failed_at: latest.failed_at, last_status_code: latest.status_code)
        return suppression
      end

      activate!(suppression, failures, latest)
    end

    private

    def counted_failures(suppression)
      scope = MailDeliveryFailure.joins(:mail_delivery).includes(:mail_delivery)
                                 .where(email_digest: @email_digest, failed_at: (@now - WINDOW)..@now)
      scope = scope.where("mail_deliveries.sent_at > ?", suppression.count_from) if suppression&.count_from
      scope
    end

    def activate!(suppression, failures, latest)
      attributes = {
        status: :active,
        reason: "直近#{WINDOW.in_days.to_i}日以内に別々の#{failures.size}通が宛先側の理由で配信できませんでした" \
                "（最後: #{latest.status_code} #{FailureClassifier.label_for(latest.status_code)}）",
        failure_count: failures.size,
        last_failed_at: latest.failed_at,
        last_status_code: latest.status_code,
        suppressed_at: @now,
        released_at: nil,
        released_by_admin_id: nil,
        customer_id: latest.mail_delivery.customer_id || suppression&.customer_id
      }
      if suppression
        suppression.update!(attributes)
        suppression
      else
        MailDeliverySuppression.transaction(requires_new: true) do
          MailDeliverySuppression.create!(attributes.merge(email_digest: @email_digest))
        end
      end
    rescue ActiveRecord::RecordNotUnique
      # 同時に取り込んだ別の通知が先に作った。作られた行で判定し直す。
      self.class.call(@email_digest, now: @now)
    end
  end
end
