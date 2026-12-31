module Business
  module MediaUploads
    # 保存している NAKAMA の動画の件数・容量を、全体とコミュニティごとに集計する(DB の記録だけを使う。何も変更しない)。
    # スレッドの動画は、そのプロジェクトのコミュニティに数える。個別メッセージはコミュニティに属さないため別に数える。
    # 拒否した動画は、保存先の本体を削除済みとして数えない(削除に失敗して残ったものは StorageAudit で確かめる)。
    # 目安を超えても、投稿は止めない(warnings に理由を入れるだけ)。
    class StorageReport
      TOTAL_WARNING_SIZE = 20.gigabytes
      COMMUNITY_WARNING_SIZE = 5.gigabytes

      Usage = Struct.new(:count, :bytes) do
        def add(count, bytes)
          self.count += count
          self.bytes += bytes
        end
      end

      Result = Struct.new(:total, :communities, :direct_messages, :unknown, :warnings, keyword_init: true)

      def self.call
        new.call
      end

      def call
        total = Usage.new(0, 0)
        direct_messages = Usage.new(0, 0)
        unknown = Usage.new(0, 0) # 宛先が削除されたもの
        communities = Hash.new { |hash, id| hash[id] = Usage.new(0, 0) }

        rows = usage_rows
        thread_communities = ProjectThread.joins(:project).where(id: target_ids(rows, "ProjectThread")).pluck(:id, "projects.community_id").to_h
        existing = Community.where(id: target_ids(rows, "Community") + thread_communities.values.uniq).pluck(:id).to_set

        rows.each do |type, id, count, bytes|
          total.add(count, bytes)
          next direct_messages.add(count, bytes) if type == "BusinessDirectConversation"

          community_id = type == "Community" ? id : thread_communities[id]
          (existing.include?(community_id) ? communities[community_id] : unknown).add(count, bytes)
        end

        sorted = communities.sort_by { |id, usage| [-usage.bytes, id] }.to_h
        Result.new(total: total, communities: sorted, direct_messages: direct_messages, unknown: unknown, warnings: warnings(total, sorted))
      end

      private

      def usage_rows
        BusinessMediaUpload.video.where.not(status: :rejected).group(:target_type, :target_id)
          .pluck(:target_type, :target_id, Arel.sql("COUNT(*)"), Arel.sql("SUM(byte_size)"))
          .map { |type, id, count, bytes| [type, id, count.to_i, bytes.to_i] }
      end

      def target_ids(rows, type)
        rows.select { |row| row[0] == type }.map { |row| row[1] }
      end

      def warnings(total, communities)
        messages = []
        messages << warning("全体", total.bytes, TOTAL_WARNING_SIZE) if total.bytes > TOTAL_WARNING_SIZE
        communities.each do |id, usage|
          messages << warning("community_id=#{id}", usage.bytes, COMMUNITY_WARNING_SIZE) if usage.bytes > COMMUNITY_WARNING_SIZE
        end
        messages
      end

      def warning(label, bytes, limit)
        "#{label} の動画が目安を超えています(#{(bytes / 1.gigabyte.to_f).round(2)}GB / 目安 #{limit / 1.gigabyte}GB)"
      end
    end
  end
end
