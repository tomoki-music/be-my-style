module MailDeliverySuppressions
  # 受信した配送通知1通(生のメール)を取り込み、宛先ごとの結果を返す。何度取り込んでも結果は増えない。
  #
  # 結果(outcome):
  #   :not_dsn            構造化された配送通知ではない(件名・本文だけの通知や普通のメール)
  #   :unmatched          BeMyStyle の送信記録に無い Message-ID(個人のメールなど)
  #   :recipient_mismatch 送信記録の宛先と通知の宛先が一致しない
  #   :not_counted        配送途中の通知・成功・宛先側ではない理由
  #   :duplicate          同じ1通の最終失敗はすでに記録済み
  #   :recorded           最終失敗として新しく記録した
  # ログ・結果にはメールアドレスを入れない。
  class DsnIngestor
    Outcome = Struct.new(:outcome, :mail_delivery_id, :status, keyword_init: true)

    def self.call(raw, now: Time.current)
      new(raw, now: now).call
    end

    def initialize(raw, now: Time.current)
      @raw = raw
      @now = now
    end

    def call
      report = DsnParser.call(@raw)
      return [Outcome.new(outcome: :not_dsn)] if report.nil?

      delivery = report.original_message_id.present? && MailDelivery.find_by(message_id: report.original_message_id)
      return [Outcome.new(outcome: :unmatched)] unless delivery

      report.recipients.map { |recipient| ingest(delivery, recipient, report) }
    end

    private

    def ingest(delivery, recipient, report)
      base = { mail_delivery_id: delivery.id, status: recipient.status }
      return Outcome.new(outcome: :recipient_mismatch, **base) unless same_recipient?(delivery, recipient)
      return Outcome.new(outcome: :not_counted, **base) unless FailureClassifier.counted?(action: recipient.action, status: recipient.status)

      # 失敗の記録と停止判定は一緒に確定させる(途中で落ちたら両方とも無かったことにし、再取り込みでやり直せるように)。
      MailDeliveryFailure.transaction(requires_new: true) do
        MailDeliveryFailure.create!(
          mail_delivery: delivery,
          email_digest: delivery.email_digest,
          mail_ref: delivery.mail_ref,
          status_code: recipient.status,
          failed_at: failed_at(delivery, report)
        )
        Evaluator.call(delivery.email_digest, now: @now)
      end
      Outcome.new(outcome: :recorded, **base)
    rescue ActiveRecord::RecordNotUnique
      Outcome.new(outcome: :duplicate, **base)
    end

    def same_recipient?(delivery, recipient)
      [recipient.final_recipient, recipient.original_recipient].compact.any? do |address|
        ActiveSupport::SecurityUtils.secure_compare(MailDeliverySuppressions.email_digest(address), delivery.email_digest)
      end
    end

    # 通知の日時は送信時刻〜現在の範囲に収める(相手サーバーの時計のずれで窓の外に出ないように)。
    def failed_at(delivery, report)
      reported = report.reported_at || @now
      reported.clamp(delivery.sent_at, [@now, delivery.sent_at].max)
    end
  end
end
