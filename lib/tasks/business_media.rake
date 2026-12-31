namespace :business_media do
  desc "NAKAMA の動画・音声のアップロードを片づける(未送信の削除・検証のやり直し・拒否した添付の整理)。cron で1時間ごとに実行する"
  task cleanup: :environment do
    result = Business::MediaUploads::Cleanup.call
    puts "[business_media:cleanup] #{result.map { |key, value| "#{key}=#{value}" }.join(' ')}"
    Business::MediaUploads::StorageReport.call.warnings.each { |message| puts "[business_media:storage] 警告: #{message}" }
  end

  desc "NAKAMA の動画・音声のアップロードの状況(件数と合計容量。ファイル名・会員は出さない)"
  task status: :environment do
    scope = BusinessMediaUpload.all
    puts "uploads=#{scope.count} bytes=#{scope.sum(:byte_size)}"
    BusinessMediaUpload.statuses.each_key do |status|
      rows = scope.where(status: status)
      puts "  #{status}: count=#{rows.count} bytes=#{rows.sum(:byte_size)}"
    end
    puts "  unattached: count=#{scope.unattached.count}"
  end

  desc "保存している NAKAMA の動画の件数・容量(全体・コミュニティ別)と、目安を超えたものの警告。DB の参照のみ"
  task storage_report: :environment do
    format_usage = ->(usage) { "count=#{usage.count} bytes=#{usage.bytes} (#{(usage.bytes / 1.gigabyte.to_f).round(2)}GB)" }
    report = Business::MediaUploads::StorageReport.call
    puts "total: #{format_usage.call(report.total)}"
    report.communities.each { |id, usage| puts "  community_id=#{id}: #{format_usage.call(usage)}" }
    puts "  direct_messages: #{format_usage.call(report.direct_messages)}"
    puts "  unknown(宛先が削除済み): #{format_usage.call(report.unknown)}"
    report.warnings.each { |message| puts "警告: #{message}" }
    puts "警告なし" if report.warnings.empty?
  end

  desc "保存先に残っている NAKAMA の動画を DB の記録と照らし合わせる(読み取り専用)。storage_audit[keys] で該当するファイルのキーも出す"
  task :storage_audit, [:detail] => :environment do |_task, args|
    result =
      begin
        Business::MediaUploads::StorageAudit.call
      rescue StandardError => e
        # 保存先の例外の本文には、バケットや利用者の識別子が入ることがあるため、種類だけを出す。
        abort "保存先を確認できませんでした(#{e.class})。S3 では、アプリの IAM ユーザーに s3:ListBucket の権限が必要です。"
      end
    puts "objects=#{result.objects} bytes=#{result.bytes}"
    puts "  orphans(DB に記録なし): count=#{result.orphans.size} bytes=#{result.orphans.sum(&:size)}"
    puts "  rejected_remains(拒否後も残存): count=#{result.rejected_remains.size} bytes=#{result.rejected_remains.sum(&:size)}"
    puts "  missing(本体なし): count=#{result.missing.size}"
    puts "  unprefixed(接頭辞を付ける前の動画。照合の対象外): count=#{result.unprefixed}"
    if args[:detail] == "keys"
      { orphan: result.orphans.map(&:key), rejected: result.rejected_remains.map(&:key), missing: result.missing }.each do |label, keys|
        keys.each { |key| puts "  #{label} #{key}" }
      end
    end
  end
end
