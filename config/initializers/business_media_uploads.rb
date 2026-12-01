# NAKAMA の動画・音声の添付の記録(BusinessMediaUpload)を、ファイル(ActiveStorage::Blob)から引けるようにする。
# 一覧の表示で添付ごとに検証の状態を確かめるため。ファイルの削除と一緒に記録も消える(外部キーの cascade)。
ActiveSupport.on_load(:active_storage_blob) do
  has_one :business_media_upload, class_name: "BusinessMediaUpload", foreign_key: :blob_id, inverse_of: :blob
end
