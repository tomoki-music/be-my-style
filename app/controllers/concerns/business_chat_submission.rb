# CommunityPost / ProjectChat / BusinessDirectMessage の送信パラメータを組み立てる共通処理。
# スタンプ・添付の妥当性はモデル(BusinessChatContent)側で検証する。
#
# 添付は2通り:
#   attachments[]       画像・資料(フォームでそのまま送る。1ファイル10MBまで)
#   media_signed_ids[]  動画・音声(ブラウザから保存先へ直接アップロード済みのファイルの signed_id。Business::MediaUploadsController)
# 動画・音声は、送信した本人がアップロードし、まだ投稿に使っておらず、検証で拒否されていないものだけを添付にする。
module BusinessChatSubmission
  extend ActiveSupport::Concern

  private

  # 添付を受け付けられない場合(件数の上限・使えない動画・音声)は、ファイルを読み込む前に nil を返して送信を止める。
  # 理由は business_chat_too_many_files_message で取り出す。
  def business_chat_attributes(param_key)
    permitted = params.require(param_key).permit(:body, :stamp_type, attachments: [], media_signed_ids: [])
    files = Array(permitted.delete(:attachments)).select { |file| file.respond_to?(:original_filename) }
    signed_ids = Array(permitted.delete(:media_signed_ids)).reject(&:blank?).uniq
    if files.size + signed_ids.size > BusinessChatContent::MAX_ATTACHMENTS
      @business_chat_media_blobs = media_blobs_owned_by_current_customer(signed_ids)
      return
    end

    blobs = media_blobs_owned_by_current_customer(signed_ids)
    @business_chat_media_blobs = blobs
    if blobs.size != signed_ids.size
      @business_chat_attributes_error = "アップロードした動画・音声を確認できませんでした。お手数ですが、もう一度選んでください。"
      return
    end

    permitted.merge(attachments: files + blobs, content_format: :plain)
  end

  def media_blobs_owned_by_current_customer(signed_ids)
    return [] if signed_ids.empty?

    blobs = signed_ids.filter_map { |signed_id| ActiveStorage::Blob.find_signed(signed_id) }
    usable_ids = BusinessMediaUpload.where(blob_id: blobs.map(&:id), customer_id: current_customer.id)
      .where.not(status: :rejected).unattached.pluck(:blob_id)
    blobs.select { |blob| usable_ids.include?(blob.id) }
  end

  # 送信に失敗して入力欄へ戻すとき、ブラウザに保存した本文を入力欄へ戻させる(business/chat_composer.js)。
  # 選んだファイルはブラウザの制約で戻せないため、本文だけを対象にする。
  # この送信のためにアップロードした動画・音声は投稿に使われなかったため、保存先からも削除する(選び直してもらう)。
  def redirect_after_business_chat_failure(path, message)
    discard_unsent_business_media
    flash[:business_chat_restore_draft] = true
    redirect_to path, alert: message
  end

  def discard_unsent_business_media
    Array(@business_chat_media_blobs).each do |blob|
      blob.reload
      blob.purge unless ActiveStorage::Attachment.exists?(blob_id: blob.id)
    rescue ActiveRecord::RecordNotFound
      next
    end
  end

  def business_chat_too_many_files_message
    @business_chat_attributes_error || "添付ファイルは#{BusinessChatContent::MAX_ATTACHMENTS}件までです"
  end

  def business_chat_error_message(record)
    messages = record.errors[:base].presence || record.errors.full_messages
    "送信できませんでした：#{messages.uniq.join(' / ')}"
  end
end
