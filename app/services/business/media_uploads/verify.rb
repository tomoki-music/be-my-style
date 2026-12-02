module Business
  module MediaUploads
    # アップロードされた動画・音声を検証し、結果を記録する。
    #   合格: verified にし、ファイルの content_type を中身から判定した正規の形式にそろえる(再生時の Content-Type)
    #   不合格: rejected と理由を記録し、保存先のファイル本体を削除する(投稿の添付の記録は、投稿者に理由を出すため残す)
    # 投稿に使われていないアップロードは検証しない(片づけの対象。Cleanup)。何度呼んでも結果は同じ。
    # 試みた回数を数え、保存先の不調などで MAX_VERIFICATION_ATTEMPTS 回に達しても結果が出ないものは拒否する。
    class Verify
      def self.call(upload)
        new(upload).call
      end

      def initialize(upload)
        @upload = upload
      end

      def call
        return @upload unless @upload.pending? && @upload.attached?

        blob = @upload.blob
        return give_up(blob) if @upload.verification_attempts >= BusinessMediaUpload::MAX_VERIFICATION_ATTEMPTS

        BusinessMediaUpload.where(id: @upload.id).update_all(["verification_attempts = verification_attempts + 1"])
        result = Inspector.call(blob, kind: @upload.kind)
        result.ok? ? accept(blob, result) : reject(blob, result)
        @upload
      rescue StandardError => e
        # 保存先に一時的につながらないなど。pending のまま残し、片づけの処理で積み直す。
        Rails.logger.error("[Business::MediaUploads::Verify] upload_id=#{@upload&.id} #{e.class}: #{e.message}")
        @upload
      end

      private

      def accept(blob, result)
        canonical = BusinessMediaUpload::FORMATS.dig(result.format, :canonical)
        blob.update_columns(content_type: canonical) if canonical && blob.content_type != canonical
        @upload.update!(status: :verified, detected_format: result.format, duration_seconds: result.duration,
                        verified_at: Time.current, rejection_reason: nil)
      end

      def reject(blob, result)
        @upload.update!(status: :rejected, detected_format: result.format, rejection_reason: result.reason)
        blob.service.delete(blob.key)
      end

      def give_up(blob)
        reject(blob, Inspector::Result.new(ok: false, reason: "時間をおいて確認しましたが、ファイルを確認できませんでした"))
        @upload
      end
    end
  end
end
