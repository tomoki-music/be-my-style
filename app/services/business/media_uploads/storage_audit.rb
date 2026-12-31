module Business
  module MediaUploads
    # 保存先に残っている NAKAMA の動画を、DB の記録と照らし合わせる。読み取り専用(一覧の取得と存在の確認だけ。削除・移動はしない)。
    # 対象は専用の接頭辞(BusinessMediaUpload::VIDEO_KEY_PREFIX)の下だけ。接頭辞を付ける前の動画は、ほかのファイルと
    # 見分けられないため、件数だけを出す(unprefixed)。
    #   orphans          : 保存先にあるが DB に記録がない(記録を消した後の本体の削除に失敗した・取り消しと同時に送り終えた等)
    #   rejected_remains : 検証で拒否したのに本体が残っている(拒否した時点の削除に失敗した)
    #   missing          : 投稿に付いているのに保存先に本体がない
    # アップロードや削除の途中のものを数えないよう、GRACE より新しいものは除き、orphans は最後にもう一度存在を確かめる。
    # 保存先の一覧を取る権限(S3 では s3:ListBucket)がない場合は、保存先の例外がそのまま上がる(呼び出し側で案内する)。
    class StorageAudit
      GRACE = 2.hours
      BATCH = 500

      StoredObject = Struct.new(:key, :size, :last_modified)
      Result = Struct.new(:objects, :bytes, :orphans, :rejected_remains, :missing, :unprefixed, keyword_init: true)

      def self.call(now: Time.current)
        new(now).call
      end

      def initialize(now)
        @cutoff = now - GRACE
        @service = ActiveStorage::Blob.service
        @prefix = BusinessMediaUpload::VIDEO_KEY_PREFIX
      end

      def call
        objects = stored_objects
        settled = objects.select { |object| object.last_modified < @cutoff }
        Result.new(
          objects: objects.size, bytes: objects.sum(&:size),
          orphans: find_orphans(settled), rejected_remains: find_rejected_remains(settled),
          missing: find_missing(objects), unprefixed: videos.where.not(prefixed).count
        )
      end

      private

      def find_orphans(objects)
        without_record = objects.each_slice(BATCH).flat_map do |slice|
          known = ActiveStorage::Blob.where(key: slice.map(&:key)).pluck(:key).to_set
          slice.reject { |object| known.include?(object.key) }
        end
        without_record.select { |object| @service.exist?(object.key) }
      end

      def find_rejected_remains(objects)
        objects.each_slice(BATCH).flat_map do |slice|
          rejected = videos.rejected.where(active_storage_blobs: { key: slice.map(&:key) }).pluck("active_storage_blobs.key").to_set
          slice.select { |object| rejected.include?(object.key) }
        end
      end

      def find_missing(objects)
        stored = objects.map(&:key).to_set
        videos.where(prefixed).where.not(status: :rejected).where("business_media_uploads.created_at < ?", @cutoff)
          .where(blob_id: ActiveStorage::Attachment.select(:blob_id))
          .pluck("active_storage_blobs.key").reject { |key| stored.include?(key) }
      end

      def videos
        BusinessMediaUpload.video.joins(:blob)
      end

      def prefixed
        ActiveStorage::Blob.arel_table[:key].matches("#{@prefix}%")
      end

      # 本番は S3、開発・テストはディスク。
      def stored_objects
        if @service.respond_to?(:bucket)
          @service.bucket.objects(prefix: @prefix).map { |object| StoredObject.new(object.key, object.size, object.last_modified) }
        else
          Dir.glob(File.join(File.dirname(@service.path_for("#{@prefix}probe")), "*")).select { |path| File.file?(path) }.map do |path|
            StoredObject.new("#{@prefix}#{File.basename(path)}", File.size(path), File.mtime(path))
          end
        end
      end
    end
  end
end
