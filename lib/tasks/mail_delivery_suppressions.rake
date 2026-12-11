namespace :mail_delivery_suppressions do
  # 保存した配送通知(.eml)を取り込む。BeMyStyle の送信記録(Message-ID と宛先)に一致するものだけを使う。
  # 同じファイルを何度取り込んでも失敗件数は増えない。出力は件数だけ(メールアドレスは出さない)。
  #   bin/rails "mail_delivery_suppressions:import_dsn[/path/to/dir_or_file.eml]"
  desc "配送通知(.eml)を取り込み、宛先エラーが続いたアドレスの案内メールを停止する"
  task :import_dsn, [:path] => :environment do |_task, args|
    path = args[:path].to_s
    abort "path を指定してください" if path.blank?

    files = File.directory?(path) ? Dir.glob(File.join(path, "**", "*.eml")).sort : [path]
    counts = Hash.new(0)
    files.each do |file|
      MailDeliverySuppressions::DsnIngestor.call(File.binread(file)).each { |result| counts[result.outcome] += 1 }
    end

    puts "files=#{files.size} " + counts.sort.map { |outcome, count| "#{outcome}=#{count}" }.join(" ")
    puts "active_suppressions=#{MailDeliverySuppression.active.count}"
  end

  desc "案内メールの配信停止の件数を表示する(読み取りのみ)"
  task status: :environment do
    puts MailDeliverySuppressions.settings_summary
    puts "mail_deliveries=#{MailDelivery.count} failures=#{MailDeliveryFailure.count} " \
         "active=#{MailDeliverySuppression.active.count} released=#{MailDeliverySuppression.released.count}"
    MailDeliveryInboxCursor.order(:id).each do |cursor|
      puts "inbox_cursor id=#{cursor.id} last_uid=#{cursor.last_uid} last_polled_at=#{cursor.last_polled_at&.iso8601} " \
           "last_succeeded_at=#{cursor.last_succeeded_at&.iso8601} last_error=#{cursor.last_error_class} " \
           "last_result=#{cursor.last_result}"
    end
  end

  # 配送確認メールを運営のテスト用アドレスに1通送る(会員のアドレス・運営以外のドメインには送らない)。
  # 出力は Message-ID と確認番号だけ。戻ってきた通知は inspect_dsn か、専用受信箱の取り込み結果で確かめる。
  #   bin/rails "mail_delivery_suppressions:send_probe[テスト用アドレス]"
  desc "配送確認メールを運営のテスト用アドレスに1通送る"
  task :send_probe, [:to] => :environment do |_task, args|
    result = MailDeliverySuppressions::Probe.call(args[:to])
    unless result.accepted?
      abort "suppressed_before_send token=#{result.token} (停止中の宛先のため SMTP に渡していません。" \
            "送信・照合の確認にはなりません。管理画面で解除してから再実行してください)"
    end
    # 送信サーバーが受け付けたところまで。最終的に届いたか・通知が戻るかは、この時点では分からない。
    puts "accepted route=#{result.route} message_id=#{result.message_id} token=#{result.token} " \
         "sent_record=#{MailDelivery.exists?(message_id: result.message_id)}"
  rescue MailDeliverySuppressions::Probe::NotAllowed, MailDeliverySuppressions::Probe::RouteNotReady => e
    abort e.message
  rescue Net::SMTPFatalError, Net::SMTPSyntaxError, Net::SMTPServerBusy, Net::SMTPAuthenticationError => e
    # 送信時点で拒否された(配送通知は作られない)。応答の文言は宛先を含みうるため出さない。
    abort "rejected_at_send error=#{e.class.name} (配送通知は発生しません。IMAP 経由の照合は未確認として記録してください)"
  end

  # 保存した通知(.eml)1通の構造だけを表示する(読み取りのみ。記録・停止判定はしない)。アドレス・本文は出さない。
  #   bin/rails "mail_delivery_suppressions:inspect_dsn[/path/to/notice.eml,送ったMessage-ID,送った宛先]"
  desc "配送通知(.eml)に、元メールの Message-ID と宛先が構造化された形で残っているかを表示する"
  task :inspect_dsn, [:path, :message_id, :recipient] => :environment do |_task, args|
    report = MailDeliverySuppressions::DsnParser.call(File.binread(args[:path].to_s))
    if report.nil?
      puts "structured_dsn=no (message/delivery-status がありません。停止判定には使われません)"
      next
    end

    expected_id = args[:message_id].to_s.strip.delete_prefix("<").delete_suffix(">")
    expected_digest = args[:recipient].present? ? MailDeliverySuppressions.email_digest(args[:recipient]) : nil
    puts "structured_dsn=yes recipients=#{report.recipients.size} " \
         "original_message_id=#{report.original_message_id.present? ? 'present' : 'missing'} " \
         "message_id_match=#{expected_id.present? ? (report.original_message_id.to_s == expected_id) : 'not_checked'} " \
         "sent_record=#{report.original_message_id.present? && MailDelivery.exists?(message_id: report.original_message_id)}"
    report.recipients.each_with_index do |recipient, index|
      addresses = [recipient.final_recipient, recipient.original_recipient].compact
      matched = expected_digest && addresses.any? { |address| MailDeliverySuppressions.email_digest(address) == expected_digest }
      puts "recipient[#{index}] action=#{recipient.action} status=#{recipient.status.presence || 'missing'} " \
           "counted=#{MailDeliverySuppressions::FailureClassifier.counted?(action: recipient.action, status: recipient.status)} " \
           "recipient_match=#{expected_digest ? matched : 'not_checked'}"
    end
  end
end
