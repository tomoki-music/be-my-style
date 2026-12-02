# CommunityPost / ProjectChat / BusinessDirectMessage の送信パラメータを組み立てる共通処理。
# スタンプ・添付の妥当性はモデル(BusinessChatContent)側で検証する。
#
# 添付は2通り:
#   attachments[]       画像・資料(フォームでそのまま送る。1ファイル10MBまで)
#   media_signed_ids[]  動画・音声(ブラウザから保存先へ直接アップロード済みのファイルの signed_id。Business::MediaUploadsController)
# 動画・音声は、送信した本人がこの添付先(media_target)に向けてアップロードし、まだ投稿に使っておらず、検証で拒否されて
# いないものだけを添付にする。さらに1件ずつ確保(BusinessMediaUpload.claim)し、同じファイルを同時に別の投稿へ付けたり、
# 添付の途中で取り消し・片づけに削除されたりしないようにする。送信に失敗したら、この送信で確保したものだけを削除する。
module BusinessChatSubmission
  extend ActiveSupport::Concern

  MEDIA_UNAVAILABLE_MESSAGE = "アップロードした動画・音声を確認できませんでした。お手数ですが、もう一度選んでください。".freeze

  private

  # 添付を受け付けられない場合(件数の上限・使えない動画・音声)は、ファイルを読み込む前に nil を返して送信を止める。
  # 理由は business_chat_too_many_files_message で取り出す。
  # media_target: 投稿の宛先(Community / ProjectThread / BusinessDirectConversation)。権限の確認は呼び出し側で済ませておく。
  def business_chat_attributes(param_key, media_target:)
    permitted = params.require(param_key).permit(:body, :stamp_type, attachments: [], media_signed_ids: [])
    files = Array(permitted.delete(:attachments)).select { |file| file.respond_to?(:original_filename) }
    signed_ids = Array(permitted.delete(:media_signed_ids)).reject(&:blank?).uniq
    @business_chat_media_blobs = claim_business_media_blobs(signed_ids, media_target)
    return if files.size + signed_ids.size > BusinessChatContent::MAX_ATTACHMENTS

    if @business_chat_media_blobs.size != signed_ids.size
      @business_chat_attributes_error = MEDIA_UNAVAILABLE_MESSAGE
      return
    end

    permitted.merge(attachments: files + @business_chat_media_blobs, content_format: :plain)
  end

  # 本人がこの添付先に向けてアップロードした、未使用・未拒否のファイルを確保して返す(確保できたものだけ)。
  def claim_business_media_blobs(signed_ids, media_target)
    return [] if signed_ids.empty? || media_target.nil?

    blobs = signed_ids.filter_map { |signed_id| ActiveStorage::Blob.find_signed(signed_id) }
    uploads = BusinessMediaUpload.where(blob_id: blobs.map(&:id), customer_id: current_customer.id)
      .for_target(media_target).where.not(status: :rejected).unattached.index_by(&:blob_id)
    blobs.select { |blob| uploads[blob.id] && BusinessMediaUpload.claim(uploads[blob.id].id) }
  end

  # 送信に失敗して入力欄へ戻すとき、ブラウザに保存した本文を入力欄へ戻させる(business/chat_composer.js)。
  # 選んだファイルはブラウザの制約で戻せないため、本文だけを対象にする。
  # この送信のためにアップロードした動画・音声は投稿に使われなかったため、保存先からも削除する(選び直してもらう)。
  def redirect_after_business_chat_failure(path, message)
    discard_unsent_business_media
    flash[:business_chat_restore_draft] = true
    redirect_to path, alert: message
  end

  # この送信で確保したものだけが対象(他の投稿に付いたもの・他の送信が確保したものは含まれない)。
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
