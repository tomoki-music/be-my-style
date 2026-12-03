module Events
  # 演奏リスト「曲順おまかせ」版の並び順を決める。結果は Excel 上の提案に使うだけで、
  # Song#position や開始時刻は書き換えない。
  #
  # ルール:
  # - 同じドラマーの曲をできるだけ続け、交代回数を抑える。
  # - 同じ人が MAX_CONSECUTIVE 曲続けて叩いたら、その人が叩かない曲を挟む。挟める曲が残っていなければ
  #   次の曲の前に休憩目安(:break)を入れる。
  # - バンド出演曲はバンドごとにひとまとまりで、バンド内の曲順を変えない。固定ドラマーもセッション曲と
  #   同じ会員IDで数えるので、枠をまたいでも連続数を引き継ぐ。
  # - ドラマーが特定できない曲(退会済み・表示名だけの担当者・バンドにDr担当が無い)は連続数を増やしも
  #   リセットもしない(交代や休憩が確保できた根拠にしない)。曲自体にDrパートが無い通常曲は「誰も叩かない曲」として扱う。
  # - 条件が同じなら元のイベント曲順を優先するので、同じデータからは毎回同じ結果になる。
  class PerformanceOrderSuggester
    MAX_CONSECUTIVE = 5
    DRUMS = "Drums".freeze

    # 戻り値の1要素。kind は :song か :break。
    # break の drummer_ids は5曲続いて休憩が必要になった会員ID。
    Entry = Struct.new(:kind, :song, :drummer_ids, keyword_init: true)

    Unit = Struct.new(:songs, :index, keyword_init: true)

    def self.call(songs)
      new(songs).call
    end

    # songs はイベント曲順(Event#songs の position 順)に並んだ出力対象の曲。
    def initialize(songs)
      @songs = songs.uniq(&:id)
    end

    def call
      units = build_units
      @streaks = Hash.new(0)
      @previous_drummers = nil
      entries = []

      until units.empty?
        unit = units.min_by { |candidate| rank(candidate, units) }
        units.delete(unit)
        place(unit, entries)
      end

      entries
    end

    # nil: ドラマー不明 / 空の配列: Drパートの無い曲 / 配列: 叩く会員ID
    def drummer_ids_for(song)
      @drummer_ids ||= {}
      return @drummer_ids[song.id] if @drummer_ids.key?(song.id)

      @drummer_ids[song.id] = song.band_performance? ? band_drummer_ids(song) : session_drummer_ids(song)
    end

    private

    def band_drummer_ids(song)
      member = song.event_band.member_for(DRUMS)
      return nil unless member&.customer_member?

      [member.customer_id]
    end

    def session_drummer_ids(song)
      drum_parts = song.join_parts.select do |join_part|
        PerformanceHistory::PartNameNormalizer.normalize(join_part.join_part_name) == DRUMS
      end
      return [] if drum_parts.empty?

      ids = drum_parts.flat_map { |join_part| join_part.customers.reject(&:is_deleted).map(&:id) }.uniq.sort
      ids.presence
    end

    # バンドは最初の出演曲の位置にひとまとまりで置き、バンド内は元の曲順のまま。
    def build_units
      units = []
      band_units = {}
      @songs.each_with_index do |song, index|
        if song.band_performance?
          unit = band_units[song.event_band_id]
          if unit
            unit.songs << song
            next
          end
          unit = band_units[song.event_band_id] = Unit.new(songs: [song], index: index)
        else
          unit = Unit.new(songs: [song], index: index)
        end
        units << unit
      end
      units
    end

    # 小さいほど優先: 休憩目安の数 → 前のドラマーから交代しない → ドラマーが分かる → 残り曲の多いドラマー → 元の曲順
    def rank(unit, remaining_units)
      first_known = unit.songs.map { |song| drummer_ids_for(song) }.compact.first
      continues = @previous_drummers.nil? || (first_known.present? && (first_known & @previous_drummers).any?)
      unknown = first_known.nil?
      [
        simulate_breaks(unit),
        continues ? 0 : 1,
        unknown ? 1 : 0,
        -remaining_count(first_known, remaining_units),
        unit.index
      ]
    end

    def simulate_breaks(unit)
      streaks = @streaks.dup
      unit.songs.sum do |song|
        needs_break = break_needed?(streaks, song)
        streaks = Hash.new(0) if needs_break
        advance(streaks, song)
        needs_break ? 1 : 0
      end
    end

    # 同じドラマーが残り何曲叩くか(交代するとき、曲の多いドラマーから始めると後で交代曲を挟みやすい)。
    def remaining_count(drummer_ids, remaining_units)
      remaining_songs = remaining_units.flat_map(&:songs)
      if drummer_ids.nil?
        remaining_songs.count { |song| drummer_ids_for(song).nil? }
      elsif drummer_ids.empty?
        remaining_songs.count { |song| drummer_ids_for(song) == [] }
      else
        drummer_ids.map { |id| remaining_songs.count { |song| drummer_ids_for(song)&.include?(id) } }.max
      end
    end

    def place(unit, entries)
      unit.songs.each do |song|
        if break_needed?(@streaks, song)
          tired = drummer_ids_for(song).select { |id| @streaks[id] >= MAX_CONSECUTIVE }
          entries << Entry.new(kind: :break, drummer_ids: tired)
          @streaks = Hash.new(0)
        end
        advance(@streaks, song)
        drummers = drummer_ids_for(song)
        @previous_drummers = drummers if drummers.present?
        entries << Entry.new(kind: :song, song: song, drummer_ids: drummers)
      end
    end

    def break_needed?(streaks, song)
      drummers = drummer_ids_for(song)
      drummers.present? && drummers.any? { |id| streaks[id] >= MAX_CONSECUTIVE }
    end

    def advance(streaks, song)
      drummers = drummer_ids_for(song)
      return if drummers.nil?

      streaks.keys.each { |id| streaks[id] = 0 unless drummers.include?(id) }
      drummers.each { |id| streaks[id] += 1 }
    end
  end
end
