# Business のタイムライン / プロジェクトチャットに添付されたファイルの配信窓口。
# 投稿本文を閲覧できる人(タイムライン=コミュニティ参加者 / プロジェクトチャット=プロジェクト参加者 / 個別メッセージ=会話の2人)だけに、短時間で失効する署名付き URL を発行してリダイレクトする。
# 画面には ActiveStorage の恒久的な blob URL を出さないため、URL を共有されても権限を迂回できない。
class Business::ChatAttachmentsController < ApplicationController
  include ActiveStorage::SetCurrent

  URL_EXPIRES_IN = 5.minutes
  # 動画・音声は再生中のシーク(範囲を指定した読み込み)にも同じ URL を使うため、少し長めにする。
  MEDIA_URL_EXPIRES_IN = 1.hour
  THUMBNAIL_SIZE = [480, 480].freeze

  def show
    attachment = find_attachment
    # 存在有無も推測されないよう、権限が無い場合も 404 にそろえる。
    return head :not_found unless attachment && readable?(attachment.record)
    # 動画・音声は、サーバー側の検証が済むまで(投稿者本人を含めて)誰にも再生・取得させない。
    return head :not_found unless media_playable?(attachment)

    response.headers["Cache-Control"] = "private, no-store"
    redirect_to signed_url_for(attachment)
  end

  # 「確認しています」の表示を、検証が済んだら画面の再読み込みなしで差し替える(business/media_status.js)。
  # 検証中は 204、済んだら一覧の1件分の HTML、この人に見せるものが無い(ほかの人の拒否されたファイル)なら 410。
  # 検証前に再生できるようにはしない(配信は show の判定のまま)。
  def media_status
    attachment = find_attachment
    upload = attachment&.blob&.business_media_upload
    return head :not_found unless upload && readable?(attachment.record)

    response.headers["Cache-Control"] = "private, no-store"
    return head :no_content if upload.pending?
    return head :gone if upload.rejected? && attachment.record.customer_id != current_customer.id

    render partial: "business/chat/media_item", formats: [:html], locals: { file: attachment }
  end

  private

  def find_attachment
    ActiveStorage::Attachment.find_by(
      id: params[:id],
      name: "attachments",
      record_type: %w[CommunityPost ProjectChat BusinessDirectMessage]
    )
  end

  def readable?(record)
    case record
    # 本文を表示する画面と同じ判定(BusinessAccess)を使う。
    when CommunityPost
      current_customer.business_community_participant?(record.community)
    when ProjectChat
      current_customer.business_project_participant?(record.project)
    # 個別メッセージは会話の2人だけ(会話が無効になった後も、履歴として本人たちは見られる)。
    when BusinessDirectMessage
      record.conversation.participant?(current_customer)
    else
      false
    end
  end

  def media_playable?(attachment)
    upload = attachment.blob.business_media_upload
    upload.nil? || upload.playable?
  end

  # 画像・動画・音声はブラウザ内で表示・再生し、PDF・Office 資料は常にダウンロードさせる。
  def signed_url_for(attachment)
    return attachment.url(expires_in: MEDIA_URL_EXPIRES_IN, disposition: :inline) if attachment.blob.business_media_upload
    return attachment.url(expires_in: URL_EXPIRES_IN, disposition: :attachment) unless BusinessChatContent.inline_image?(attachment)

    target = params[:variant] == "thumb" ? thumbnail_for(attachment) : attachment
    target.url(expires_in: URL_EXPIRES_IN, disposition: :inline)
  end

  def thumbnail_for(attachment)
    attachment.variant(resize_to_limit: THUMBNAIL_SIZE).processed
  rescue StandardError => e
    # 変換できない画像でも原寸で表示できるようにする(画面側で大きさを制限している)。
    Rails.logger.warn("[Business::ChatAttachments] thumbnail failed attachment_id=#{attachment.id} #{e.class}")
    attachment
  end
end
