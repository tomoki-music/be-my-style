# Active Storage 標準の配信窓口(/rails/active_storage/blobs/... と representations/...)では、NAKAMA の動画・音声を
# 一切配信しない(検証前・検証後とも)。アップロードした本人は受付の応答で signed_id を受け取るため、標準の窓口が使えると
# 検証前のファイルを取得できてしまう。動画・音声の配信は、閲覧権限と検証の状態を確かめる Business::ChatAttachmentsController だけ。
# 標準の set_blob(ActiveStorage::SetBlob)の直後に確かめるため、変換(representation の processed)より前に止まる。
module BusinessMediaBlobGuard
  private

  def set_blob
    super
    return if performed? || @blob.nil?

    head :not_found if BusinessMediaUpload.exists?(blob_id: @blob.id)
  end
end
