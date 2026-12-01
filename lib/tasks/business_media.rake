namespace :business_media do
  desc "NAKAMA の動画・音声のアップロードを片づける(未送信の削除・検証のやり直し・拒否した添付の整理)。cron で1時間ごとに実行する"
  task cleanup: :environment do
    result = Business::MediaUploads::Cleanup.call
    puts "[business_media:cleanup] #{result.map { |key, value| "#{key}=#{value}" }.join(' ')}"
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
end
