module Homes
  # 音楽側のログイン後ホーム(/)の「① コミュニティに参加 → ② イベントに参加」に出すもの。
  #
  #   参加中  : 音楽コミュニティの参加行(CommunityCustomer)がある。イベントへのエントリー可否
  #             (Event#community_member?)と同じ判定。運営者もコミュニティ作成時に参加行が作られる。
  #   申請中  : 参加申請(Permit)があり、まだ参加行が無い。参加中としては扱わない。
  #   イベント: 参加中のコミュニティが主催・共同開催する(Event.hosted_by)、終了時刻が現在より後のもの
  #             (Event.upcoming_or_ongoing = 開催中を含む)。hosted_by は id の絞り込みなので、
  #             複数の参加先が同じイベントを開催していても1件になる。開始日時・id 順に最大5件。
  # Business(NAKAMA)のコミュニティは音楽側のホームには出さない(NAKAMA のホームで扱う)。
  class MusicCommunityFlow
    EVENT_LIMIT = 5

    Result = Struct.new(:joined, :pending, :managed_ids, :events, keyword_init: true) do
      def joined?
        joined.any?
      end
    end

    def self.call(customer, now: Time.current)
      new(customer).call(now: now)
    end

    def initialize(customer)
      @customer = customer
    end

    def call(now: Time.current)
      joined = music_communities.where(id: @customer.community_customers.select(:community_id))
        .order(updated_at: :desc, id: :desc).to_a
      pending = music_communities.where(id: @customer.permits.select(:community_id))
        .where.not(id: joined.map(&:id))
        .order(updated_at: :desc, id: :desc).to_a

      Result.new(joined: joined, pending: pending, managed_ids: managed_ids(joined), events: events_for(joined, now))
    end

    private

    def music_communities
      Community.where(domain_id: Domain.where(name: "music").select(:id))
    end

    # 「運営」表示は can_manage_community? と同じ範囲(システム管理者・オーナー・共同オーナー)。
    def managed_ids(joined)
      return joined.map(&:id).to_set if @customer.admin?

      @customer.manageable_communities.where(id: joined.map(&:id)).pluck(:id).to_set
    end

    def events_for(joined, now)
      return [] if joined.empty?

      Event.hosted_by(joined.map(&:id))
        .upcoming_or_ongoing(now)
        .order(:event_start_time, :id)
        .includes(:customer, :community, { event_communities: :community }, { songs: :join_parts })
        .with_attached_event_image
        .limit(EVENT_LIMIT)
        .to_a
    end
  end
end
