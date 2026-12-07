module Events
  # タイムスケジュール作成(Events::TimeSchedule)の曲順を決める。結果は進行表の提案に使うだけで、
  # Song#position や開始時刻は書き換えない。
  #
  # ルール:
  # - 同じドラマーの曲をできるだけ続け、交代回数を抑える。
  # - 同じ人が MAX_CONSECUTIVE 曲続けて叩いたら、その人が叩かない曲を挟む。挟める曲が残っていなければ
  #   次の曲の前に休憩目安(:break)を入れる。
  # - バンド出演曲はバンドごとにひとまとまりで、バンド内の曲順を変えない。固定ドラマーもセッション曲と
  #   同じ会員IDで数えるので、枠をまたいでも連続数を引き継ぐ。
  # - バンドの途中には休憩を入れない(1組を連続した枠として扱う)。前からの連続で途中に休憩が要るならバンドの前に
  #   入れ、それでもバンド単独で6曲以上続く曲には warning: :drum_streak を付ける(バンドを分けないと満たせない)。
  # - ドラムの条件が同じ候補の中では、直前の曲と同じベーシストの曲を優先する。
  # - ドラマーが特定できない曲(退会済み・表示名だけの担当者・バンドにDr担当が無い)は連続数を増やしも
  #   リセットもしない(交代や休憩が確保できた根拠にしない)。曲自体にDrパートが無い通常曲は「誰も叩かない曲」として扱う。
  # - 条件が同じなら元のイベント曲順を優先するので、同じデータからは毎回同じ結果になる。
  # - タイムスケジュールでは曲の代わりに演奏回(TimeScheduleMembers::Performance)を渡す。演奏回は
  #   part_customer_ids で「その回に採用した担当者」を返すので、2回演奏の曲は回ごとに別の曲として並べる。
  class PerformanceOrderSuggester
    MAX_CONSECUTIVE = 5
    DRUMS = "Drums".freeze
    BASS = "Bass".freeze

    # 戻り値の1要素。kind は :song か :break。
    # break の drummer_ids は連続を区切る必要がある会員ID。
    # song の warning が :drum_streak のときは、drummer_ids の誰かがバンド内で6曲目以降を続けて叩く。
    Entry = Struct.new(:kind, :song, :drummer_ids, :warning, keyword_init: true)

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
      @previous_bassists = nil
      entries = []

      until units.empty?
        unit = units.min_by { |candidate| rank(candidate, units) }
        units.delete(unit)
        place(unit, entries)
      end

      entries
    end

    # 主催者が決めた順番のまま並べる(タイムスケジュールの「出演順を編集」)。groups は枠ごとの曲の配列
    # (バンドは曲順どおりの曲、セッションは1曲、出演曲未登録のバンドは空)。並べ替えはせず、休憩目安と
    # 警告の付け方だけ call と同じにする。戻り値は枠ごとの [前に必要な休憩の会員ID(不要なら nil), 曲の Entry 配列]。
    # breaks_before は実際に休憩を置いた枠の番号(その枠の前に休憩がある)。そこで連続数を数え直すので、
    # 主催者が休憩の位置を決めた場合も、置いた休憩のまま「前に休憩が必要な枠」を判定できる。
    def arrange(groups, breaks_before: [])
      @streaks = Hash.new(0)
      @previous_drummers = nil
      @previous_bassists = nil
      groups.each_with_index.map do |songs, index|
        @streaks = Hash.new(0) if breaks_before.include?(index)
        entries = []
        place(Unit.new(songs: songs, index: index), entries)
        break_entry = entries.first if entries.first&.kind == :break
        [break_entry&.drummer_ids, entries.reject { |entry| entry.kind == :break }]
      end
    end

    # nil: ドラマー不明 / 空の配列: Drパートの無い曲 / 配列: 叩く会員ID
    def drummer_ids_for(song)
      @drummer_ids ||= {}
      return @drummer_ids[song.id] if @drummer_ids.key?(song.id)

      @drummer_ids[song.id] = part_customer_ids(song, DRUMS)
    end

    # ドラマーと同じ形(nil / [] / 会員ID)。ベース優先の比較にだけ使う。
    def bassist_ids_for(song)
      @bassist_ids ||= {}
      return @bassist_ids[song.id] if @bassist_ids.key?(song.id)

      @bassist_ids[song.id] = part_customer_ids(song, BASS)
    end

    private

    def part_customer_ids(song, part)
      return song.part_customer_ids(part) if song.respond_to?(:part_customer_ids)

      song.band_performance? ? band_customer_ids(song, part) : session_customer_ids(song, part)
    end

    def band_customer_ids(song, part)
      member = song.event_band.member_for(part)
      return nil unless member&.customer_member?

      [member.customer_id]
    end

    def session_customer_ids(song, part)
      parts = song.join_parts.select do |join_part|
        PerformanceHistory::PartNameNormalizer.normalize(join_part.join_part_name) == part
      end
      return [] if parts.empty?

      ids = parts.flat_map { |join_part| join_part.customers.reject(&:is_deleted).map(&:id) }.uniq.sort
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

    # 小さいほど優先: 休憩目安・要確認の数 → 前のドラマーから交代しない → ドラマーが分かる → 残り曲の多いドラマー
    # (ここまでがドラムの条件) → 直前と同じベーシスト → 元の曲順
    def rank(unit, remaining_units)
      first_known = unit.songs.map { |song| drummer_ids_for(song) }.compact.first
      continues = @previous_drummers.nil? || (first_known.present? && (first_known & @previous_drummers).any?)
      unknown = first_known.nil?
      break_before, inner_violations = plan_unit(unit)
      [
        (break_before ? 1 : 0) + inner_violations.size,
        continues ? 0 : 1,
        unknown ? 1 : 0,
        -remaining_count(first_known, remaining_units),
        same_bassist?(unit.songs.first) ? 0 : 1,
        unit.index
      ]
    end

    def same_bassist?(song)
      bassists = bassist_ids_for(song)
      @previous_bassists.present? && bassists.present? && (bassists & @previous_bassists).any?
    end

    # 今の連続数のまま置くと6曲目になる曲(違反)を数える。前からの連続を区切れば違反が減るなら、
    # 枠の前に休憩を入れる。戻り値: [前に休憩を入れるか, 休憩後も残る違反(曲, 会員ID)の配列]
    def plan_unit(unit)
      current = violations(unit, @streaks)
      fresh = violations(unit, Hash.new(0))
      current.size > fresh.size ? [true, fresh] : [false, current]
    end

    def violations(unit, initial_streaks)
      streaks = initial_streaks.dup
      unit.songs.filter_map do |song|
        tired = tired_ids(streaks, song)
        advance(streaks, song)
        [song, tired] if tired.any?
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
      break_before, = plan_unit(unit)
      if break_before
        tired = violations(unit, @streaks).flat_map(&:last).uniq.sort
        entries << Entry.new(kind: :break, drummer_ids: tired)
        @streaks = Hash.new(0)
      end

      unit.songs.each do |song|
        warning = tired_ids(@streaks, song).any? ? :drum_streak : nil
        advance(@streaks, song)
        drummers = drummer_ids_for(song)
        @previous_drummers = drummers if drummers.present?
        @previous_bassists = bassist_ids_for(song)
        entries << Entry.new(kind: :song, song: song, drummer_ids: drummers, warning: warning)
      end
    end

    # この曲を叩くと6曲目以降になる会員ID。
    def tired_ids(streaks, song)
      Array(drummer_ids_for(song)).select { |id| streaks[id] >= MAX_CONSECUTIVE }
    end

    def advance(streaks, song)
      drummers = drummer_ids_for(song)
      return if drummers.nil?

      streaks.keys.each { |id| streaks[id] = 0 unless drummers.include?(id) }
      drummers.each { |id| streaks[id] += 1 }
    end
  end
end
