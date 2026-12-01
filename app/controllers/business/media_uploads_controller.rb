# NAKAMA の動画・音声の添付を、ブラウザから保存先(S3)へ直接アップロードするための窓口。
# ファイル本体は EC2 を通らない。ここでは形式・容量・アップロードの件数と合計容量を確かめてから、署名付きの
# アップロード先(容量・チェックサム・Content-Type を固定)を返す(Business::MediaUploads::Admission)。
# Rails 標準の /rails/active_storage/direct_uploads はログイン不要のため使わない。
#
# create  : ActiveStorage.DirectUpload(business/chat_media_upload.js)が呼ぶ。応答は Rails 標準と同じ形
# destroy : 送信前に取り消したアップロード(本人のもの・投稿に使っていないものだけ)を削除する
class Business::MediaUploadsController < ApplicationController
  include ActiveStorage::SetCurrent

  before_action :authenticate_customer!
  before_action :require_business_member!

  def create
    attrs = params.require(:blob).permit(:filename, :byte_size, :checksum)
    blob = nil
    error = nil
    Business::MediaUploads::Cleanup.purge_stale_for(current_customer)
    current_customer.with_lock do
      admission = Business::MediaUploads::Admission.call(customer: current_customer, filename: attrs[:filename], byte_size: attrs[:byte_size])
      next error = admission.message unless admission.ok?

      # 自動の解析(Rails の VideoAnalyzer)はファイル全体を EC2 へダウンロードするため行わない(analyzed 済みにする)。
      # 形式・長さは Business::MediaVerificationJob が必要な範囲だけを読んで確かめる。
      blob = ActiveStorage::Blob.create_before_direct_upload!(
        filename: attrs[:filename], byte_size: attrs[:byte_size].to_i, checksum: attrs[:checksum],
        content_type: admission.content_type, metadata: { analyzed: true }
      )
      BusinessMediaUpload.create!(blob: blob, customer: current_customer, kind: admission.kind, byte_size: blob.byte_size)
    end
    return render(json: { error: error }, status: :unprocessable_entity) if error

    response.headers["Cache-Control"] = "no-store"
    render json: blob.as_json(root: false, methods: :signed_id).merge(direct_upload: {
      url: blob.service_url_for_direct_upload,
      headers: blob.service_headers_for_direct_upload
    })
  end

  def destroy
    blob = ActiveStorage::Blob.find_signed(params[:id])
    upload = blob && BusinessMediaUpload.find_by(blob_id: blob.id, customer_id: current_customer.id)
    blob.purge if upload && !upload.attached?
    head :no_content
  end

  private

  def require_business_member!
    return if current_customer.business_eligible?

    render json: { error: "NAKAMA の会員だけが利用できます" }, status: :forbidden
  end
end
