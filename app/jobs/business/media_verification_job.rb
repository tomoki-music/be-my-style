# NAKAMA の動画・音声の添付1件を検証する(Business::MediaUploads::Verify)。投稿の保存後に積む。
# 本番の AsyncAdapter では Puma の中で動くため、検証はファイルの必要な範囲だけを読む軽い処理にしている。
# 再起動などで実行されなかった検証は、Business::MediaUploads::Cleanup が積み直す。
class Business::MediaVerificationJob < ApplicationJob
  queue_as :default

  def perform(upload_id)
    upload = BusinessMediaUpload.find_by(id: upload_id)
    Business::MediaUploads::Verify.call(upload) if upload
  end
end
