# 繰り返し配信に失敗する宛先への案内メールを自動で止める。
#
# 流れ:
#   1. 案内メールの送信時に、Message-ID と宛先(email_digest)を MailDelivery に残す(MailDeliveryRecorder)。
#   2. 戻ってきた配送通知(DSN, RFC 3464 の message/delivery-status)を DsnIngestor に渡す。
#      MailDelivery の Message-ID と宛先の両方が一致したものだけを使う(BeMyStyle が送っていないメールの通知は使わない)。
#   3. Action: failed かつ宛先側の理由(FailureClassifier)の通知だけを MailDeliveryFailure に1通1件で残す。
#   4. 同じアドレスで直近 WINDOW 以内に THRESHOLD 通が最終失敗したら、MailDeliverySuppression を停止中にする(Evaluator)。
#   5. 停止中のアドレスには案内メール(KINDS)を送らない。認証・パスワード再設定・アプリ内通知などは対象外。
#      ただし ENFORCE_ENV が "true" のときだけ。それ以外は「記録のみ」で、停止条件に達した宛先にも送る
#      (本番で照合・判定の結果だけを先に確かめるため)。
#   配送通知は専用の受信箱から ImapPoller が定期的に読む(InboxConfig の環境変数が未設定なら何もしない)。
module MailDeliverySuppressions
  THRESHOLD = 3
  WINDOW = 30.days

  # 配信停止の対象にする案内メール。ここに無いメール(Devise の認証・パスワード再設定、各種の通知など)は止めない。
  KINDS = {
    "event_announcement" => "イベント案内",
    "bulk_mail" => "一斉配信",
    "deadline_reminder" => "締め切りリマインド",
    "entry_invitation" => "エントリー依頼"
  }.freeze

  # 運営が管理するテスト用アドレスにだけ送る配送確認メール(Probe)。停止判定の対象にはなるが、会員には送らない。
  PROBE_KIND = "delivery_probe".freeze
  KIND_LABELS = KINDS.merge(PROBE_KIND => "配送確認テスト").freeze

  # 送信したメールに付けるヘッダー(MailDeliveryRecorder が読む)。宛先・会員 ID などの個人情報は入れない。
  KIND_HEADER = MailDeliveryRecorder::KIND_HEADER
  REF_HEADER = MailDeliveryRecorder::REF_HEADER
  MESSAGE_ID_DOMAIN = "be-my-style.com".freeze

  SKIP_REASON = "宛先エラーが続いたため配信停止中のアドレスです（管理画面で解除できます）".freeze

  EMAIL_DIGEST_PURPOSE = "mail_delivery_suppressions/email_digest".freeze

  # アドレスの照合用の値。アドレスそのものは保存しない(大文字・小文字と前後の空白は区別しない)。
  def self.email_digest(email)
    key = Rails.application.key_generator.generate_key(EMAIL_DIGEST_PURPOSE, 32)
    OpenSSL::HMAC.hexdigest("SHA256", key, email.to_s.strip.downcase)
  end

  # 実際に送信を止めるかどうか。明示的に "true" を設定したときだけ止める(既定は記録のみ)。
  ENFORCE_ENV = "MAIL_DELIVERY_SUPPRESSION_ENFORCED".freeze

  def self.enforced?
    ENV[ENFORCE_ENV].to_s.strip == "true"
  end

  # 停止条件に達しているか(記録のみモードでも判定する。送信を止めるかどうかは suppressed?)。
  def self.reached?(email)
    MailDeliverySuppression.active_for_email?(email)
  end

  # 案内メールを送らない宛先か。記録のみモードでは常に false。
  def self.suppressed?(email)
    enforced? && reached?(email)
  end

  # 複数アドレスのうち送信を止めるものの email_digest(一覧の除外判定を1回の問い合わせで済ませる)。
  def self.suppressed_digests(emails)
    return Set.new unless enforced?

    digests = Array(emails).reject(&:blank?).map { |email| email_digest(email) }
    return Set.new if digests.empty?

    MailDeliverySuppression.active.where(email_digest: digests).pluck(:email_digest).to_set
  end

  # その実行環境(Puma・cron)で読めている設定の状態を1行で返す。段階・真偽・不足キー名だけで、値は出さない。
  # cron のスクリプトは毎回これをログに出す(手動実行ではログインシェルの環境変数が混ざり、cron と同じとは限らないため)。
  def self.settings_summary
    inbox = InboxConfig.from_env
    "mode=#{enforced? ? 'enforce' : 'record_only'} #{SenderRoute.new.summary} inbox_configured=#{inbox.configured?}" +
      (inbox.configured? ? "" : " inbox_missing=#{inbox.missing_keys.join(',')}")
  rescue StandardError => e
    # 設定の表示に失敗しても、呼び出し元(締め切りリマインドなど)の処理は止めない。
    "settings_unavailable error=#{e.class.name}"
  end
end
