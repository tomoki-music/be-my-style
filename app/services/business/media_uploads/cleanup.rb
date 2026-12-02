module Business
  module MediaUploads
    # 動画・音声のアップロードの片づけ。rails business_media:cleanup(cron で1時間ごとを想定)から呼ぶ。
    #   1. 投稿に使われないまま UNATTACHED_TTL を過ぎたアップロード(未送信・取り消し損ね・送信失敗)は、保存先のファイルごと削除する
    #      (投稿の送信が確保している最中のもの・添付になったものは削除しない)
    #   2. 投稿に使われたのに検証が終わっていないもの(再起動で検証のジョブが失われた等)は、検証をやり直す
    #      (試みた回数が BusinessMediaUpload::MAX_VERIFICATION_ATTEMPTS に達したものは Verify が拒否する)
    #   3. 拒否してから REJECTED_TTL を過ぎた添付は、投稿から外す(拒否したファイルだけ。本体は拒否した時点で削除済み)
    # 戻り値: { purged_unattached:, verified:, removed_rejected: }
    class Cleanup
      UNATTACHED_TTL = 24.hours
      VERIFY_RETRY_AFTER = 10.minutes
      REJECTED_TTL = 30.days
      BATCH = 200

      def self.call(now: Time.current)
        new(now).call
      end

      # 会員ごとの軽い片づけ(新しいアップロードの受付時に呼ぶ。cron が止まっていても溜まり続けない)。
      def self.purge_stale_for(customer, now: Time.current)
        BusinessMediaUpload.where(customer_id: customer.id).unattached.where("business_media_uploads.created_at < ?", now - UNATTACHED_TTL)
          .includes(:blob).limit(BATCH).each { |upload| purge_if_unattached(upload, now) }
      end

      # 投稿の送信が同時に添付しようとしている(確保している)もの・すでに添付になったものは削除しない。
      def self.purge_if_unattached(upload, now)
        return false unless BusinessMediaUpload.claim(upload.id, now: now)
        return false if upload.attached?

        upload.blob&.purge
        true
      end

      def initialize(now)
        @now = now
      end

      def call
        { purged_unattached: purge_unattached, verified: retry_verifications, removed_rejected: remove_rejected }
      end

      private

      def purge_unattached
        count = 0
        BusinessMediaUpload.unattached.where("business_media_uploads.created_at < ?", @now - UNATTACHED_TTL)
          .includes(:blob).find_each(batch_size: BATCH) do |upload|
          count += 1 if self.class.purge_if_unattached(upload, @now)
        rescue StandardError => e
          Rails.logger.error("[Business::MediaUploads::Cleanup] purge failed upload_id=#{upload.id} #{e.class}: #{e.message}")
        end
        count
      end

      def retry_verifications
        count = 0
        BusinessMediaUpload.pending.where("business_media_uploads.created_at < ?", @now - VERIFY_RETRY_AFTER)
          .where(blob_id: ActiveStorage::Attachment.select(:blob_id)).find_each(batch_size: BATCH) do |upload|
          Verify.call(upload)
          count += 1
        end
        count
      end

      def remove_rejected
        count = 0
        BusinessMediaUpload.rejected.where("business_media_uploads.updated_at < ?", @now - REJECTED_TTL)
          .includes(:blob).find_each(batch_size: BATCH) do |upload|
          blob = upload.blob
          ActiveStorage::Attachment.where(blob_id: blob.id).delete_all
          blob.purge
          count += 1
        rescue StandardError => e
          Rails.logger.error("[Business::MediaUploads::Cleanup] remove rejected failed upload_id=#{upload.id} #{e.class}: #{e.message}")
        end
        count
      end
    end
  end
end
