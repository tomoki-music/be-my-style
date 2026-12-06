module Events
  # イベント詳細「タイムスケジュール作成」の進行表。画面のプレビューとExcel(TimeScheduleXlsx)は、
  # どちらもこのクラスの summary_lines と table_rows をそのまま使うので、時刻・合計が必ず一致する。
  #
  # 出演枠:
  # - セッション: 成立した曲(Song#established?)1曲ずつ。1曲の持ち時間に曲間の入れ替えも含める。
  # - バンド: 1組を1枠。曲数に関係なくバンドの持ち時間で数え、枠の中に曲名を並べる。
  #   出演曲が未登録のバンドも1枠確保して「出演曲未登録」と書く(曲のあるバンドと二重には数えない)。
  # - 曲順は PerformanceOrderSuggester(ドラム → ベース → 元の曲順)。未登録バンドは曲が分からないので末尾に置く。
  #
  # 時間: 開始時刻から 準備 → 出演枠(+転換・休憩) → 片付け の順に積み上げる。
  # - 転換は、バンド同士・バンドとセッションが切り替わる箇所に1回ずつ(休憩をはさむ場合も1回、休憩の後に置く)。
  # - 休憩は指定回数を出演枠の区切りに置く。ドラマーの連続を区切るのに必要な位置 → 同じドラマーが5曲続いた位置
  #   → 時間が均等になる位置 の順。必要な休憩が回数で足りない位置は「要確認」の行で知らせる。
  # - 終了時刻を超えても曲を省いたり持ち時間を縮めたりはせず、超過分を表示するだけにする。
  class TimeSchedule
    HEADERS = ["No.", "開始", "終了", "分", "区分", "内容", "ドラム", "ベース", "要確認・メモ"].freeze
    KIND_LABELS = {
      prep: "準備", session: "セッション", band: "バンド", changeover: "転換", break: "休憩",
      cleanup: "片付け", notice: "要確認"
    }.freeze
    UNREGISTERED_LABEL = "出演曲未登録".freeze
    NONE = "—".freeze
    MAX_CONSECUTIVE = PerformanceOrderSuggester::MAX_CONSECUTIVE

    Block = Struct.new(:kind, :band, :songs, :warning_drummer_ids, keyword_init: true) do
      def band?
        kind == :band
      end
    end

    Row = Struct.new(:kind, :number, :start_minute, :end_minute, :title, :drummer, :bassist, :note, keyword_init: true) do
      def minutes
        end_minute - start_minute if start_minute && end_minute
      end

      def warning?
        kind == :notice || note.to_s.start_with?("要確認")
      end
    end

    attr_reader :settings, :rows

    def initialize(event, settings, now: Time.current)
      raise ArgumentError, "invalid settings" unless settings.valid?

      @event = event
      @settings = settings
      all_songs = event.songs.includes(join_parts: :customers, event_band: { members: :customer }).to_a.uniq(&:id)
      # バンド曲はバンド枠として必ず載せ、セッション曲は成立した曲だけ(演奏リスト成立曲のみ版と同じ判定)。
      @songs = all_songs.select { |song| song.band_performance? || song.established?(now: now) }
      band_ids_with_songs = all_songs.map(&:event_band_id).compact.to_set
      @unregistered_bands = event.event_bands.includes(members: :customer).reject { |band| band_ids_with_songs.include?(band.id) }
      build
    end

    def self.format_time(minute)
      format("%<h>d:%<m>02d", h: minute / 60, m: minute % 60)
    end

    def self.format_duration(minutes)
      return "#{minutes}分" if minutes < 60

      hours, rest = minutes.divmod(60)
      "#{minutes}分（#{hours}時間#{rest.positive? ? "#{rest}分" : ''}）"
    end

    def total_minutes
      @rows.sum { |row| row.minutes.to_i }
    end

    def planned_end
      settings.start_time + total_minutes
    end

    # 余りは正、超過は負。
    def remaining_minutes
      settings.end_time - planned_end
    end

    def remaining_label
      if remaining_minutes.positive? then "余り#{remaining_minutes}分"
      elsif remaining_minutes.negative? then "#{-remaining_minutes}分超過"
      else "ぴったり（余り0分）"
      end
    end

    def changeover_count
      @rows.count { |row| row.kind == :changeover }
    end

    def placed_break_count
      @rows.count { |row| row.kind == :break }
    end

    def warnings?
      @rows.any?(&:warning?)
    end

    def warning_count
      @rows.count(&:warning?)
    end

    # 時間の調整案(TimeScheduleAdjustments)の見積もり用。各設定値(分)が所要時間に何回加算されるか。
    # 曲順・枠・休憩の位置の数は持ち時間に左右されないので、所要時間はこの係数の一次式になる。
    def minute_coefficients
      {
        band_minutes: @blocks.count { |block| block.band? && settings.band_override_for(block.band).nil? },
        session_song_minutes: @blocks.count { |block| block.kind == :session },
        changeover_minutes: @blocks.each_cons(2).count { |previous, block| changeover?(previous, block) },
        break_minutes: placed_break_count,
        prep_minutes: 1,
        cleanup_minutes: 1
      }
    end

    # プレビュー上部とExcel上部に出す [見出し, 値]。
    def summary_lines
      fmt = self.class
      [
        ["利用可能時間", "#{fmt.format_time(settings.start_time)}〜#{fmt.format_time(settings.end_time)}　#{fmt.format_duration(settings.available_minutes)}"],
        ["所要時間", fmt.format_duration(total_minutes)],
        ["終了予定", fmt.format_time(planned_end)],
        ["余り／超過", remaining_label],
        ["内訳", breakdown_label]
      ]
    end

    # 進行表の各行(文字列の配列。HEADERS の順)。
    def table_rows
      @rows.map do |row|
        [
          row.number.to_s,
          row.start_minute ? self.class.format_time(row.start_minute) : "",
          row.end_minute ? self.class.format_time(row.end_minute) : "",
          row.minutes ? row.minutes.to_s : "",
          KIND_LABELS.fetch(row.kind),
          row.title.to_s,
          row.drummer.to_s,
          row.bassist.to_s,
          row.note.to_s
        ]
      end
    end

    private

    def breakdown_label
      session_count = @blocks.count { |block| block.kind == :session }
      band_count = @blocks.count(&:band?)
      band_text = settings.band_overrides? ? "バンド#{band_count}組（持ち時間は個別設定あり）" : "バンド#{band_count}組×#{settings.band_minutes}分"
      [
        "準備#{settings.prep_minutes}分",
        band_text,
        "セッション#{session_count}曲×#{settings.session_song_minutes}分",
        "転換#{changeover_count}回×#{settings.changeover_minutes}分",
        "休憩#{placed_break_count}回×#{settings.break_minutes}分",
        "片付け#{settings.cleanup_minutes}分"
      ].join("／")
    end

    def build
      @suggester = PerformanceOrderSuggester.new(@songs)
      @blocks, @required_breaks = group_blocks(@suggester.call)
      @blocks += @unregistered_bands.map { |band| Block.new(kind: :band, band: band, songs: [], warning_drummer_ids: []) }
      break_positions, unplaced = choose_break_positions
      @rows = build_rows(break_positions, unplaced)
    end

    # 曲順の結果を出演枠にまとめる。required_breaks は { 枠の番号 => 連続を区切る会員ID }(その枠の前に休憩が必要)。
    def group_blocks(entries)
      blocks = []
      required = {}
      pending_break = nil
      entries.each do |entry|
        if entry.kind == :break
          pending_break = entry.drummer_ids
          next
        end

        song = entry.song
        current = blocks.last
        if song.band_performance? && current&.band? && current.band.id == song.event_band_id
          current.songs << song
        else
          required[blocks.size] = pending_break if pending_break
          current = Block.new(kind: song.band_performance? ? :band : :session, band: song.event_band, songs: [song],
                              warning_drummer_ids: [])
          blocks << current
        end
        pending_break = nil
        current.warning_drummer_ids |= entry.drummer_ids if entry.warning
      end
      [blocks, required]
    end

    # 休憩を置く区切り(枠の番号。その枠の前に置く)と、置けなかった回数。
    def choose_break_positions
      count = settings.break_count
      candidates = (1...@blocks.size).to_a
      chosen = @required_breaks.keys.sort.first(count)
      preferred = five_in_a_row_positions - chosen
      chosen += preferred.first(count - chosen.size)
      chosen += evenly_spaced_positions(candidates - chosen, count - chosen.size)
      [chosen.sort, count - chosen.size]
    end

    # 直前で同じドラマーがちょうど5曲続いた区切り(必要な休憩で連続を区切った後で数える)。
    def five_in_a_row_positions
      streaks = Hash.new(0)
      positions = []
      @blocks.each_with_index do |block, index|
        streaks = Hash.new(0) if @required_breaks.key?(index)
        positions << index if index.positive? && streaks.values.any? { |value| value >= MAX_CONSECUTIVE }
        block.songs.each do |song|
          drummers = @suggester.drummer_ids_for(song)
          next if drummers.nil?

          streaks.keys.each { |id| streaks[id] = 0 unless drummers.include?(id) }
          drummers.each { |id| streaks[id] += 1 }
        end
      end
      positions - @required_breaks.keys
    end

    # 残りの休憩は、出演時間(休憩抜き)を均等に分ける位置に近い区切りへ。近さが同じなら早い方。
    def evenly_spaced_positions(candidates, count)
      return [] if count <= 0 || candidates.empty?

      offsets, total = performance_offsets
      (1..count).each_with_object([]) do |step, picked|
        remaining = candidates - picked
        break picked if remaining.empty?

        target = total * step / (count + 1.0)
        picked << remaining.min_by { |position| [(offsets[position] - target).abs, position] }
      end
    end

    # 開演からの出演時間(転換込み・休憩抜き)。戻り値: [枠ごとの開始時点の配列, 合計]
    def performance_offsets
      elapsed = 0
      starts = @blocks.each_with_index.map do |block, index|
        elapsed += settings.changeover_minutes if index.positive? && changeover?(@blocks[index - 1], block)
        start = elapsed
        elapsed += block_minutes(block)
        start
      end
      [starts, elapsed]
    end

    def changeover?(previous, block)
      previous.band? || block.band?
    end

    def block_minutes(block)
      block.band? ? settings.band_minutes_for(block.band) : settings.session_song_minutes
    end

    def build_rows(break_positions, unplaced_breaks)
      rows = []
      clock = settings.start_time
      add = lambda do |kind, minutes, **attrs|
        rows << Row.new(kind: kind, start_minute: clock, end_minute: clock + minutes, **attrs)
        clock += minutes
      end

      add.call(:prep, settings.prep_minutes, title: "準備・リハーサル") if settings.prep_minutes.positive?
      number = 0
      @blocks.each_with_index do |block, index|
        if index.positive?
          required = @required_breaks[index]
          if break_positions.include?(index)
            add.call(:break, settings.break_minutes, title: "休憩", note: break_note(required))
          elsif required
            rows << Row.new(kind: :notice, title: missing_break_message(required))
          end
          if changeover?(@blocks[index - 1], block) && settings.changeover_minutes.positive?
            add.call(:changeover, settings.changeover_minutes, title: changeover_title(@blocks[index - 1], block))
          end
        end
        number += 1
        add.call(block.kind, block_minutes(block), number: number, **block_attrs(block))
      end
      if unplaced_breaks.positive?
        rows << Row.new(kind: :notice, title: "休憩#{settings.break_count}回のうち#{unplaced_breaks}回は、置ける出演枠の区切りが足りないため入れていません。休憩回数を見直して再計算してください。")
      end
      add.call(:cleanup, settings.cleanup_minutes, title: "片付け") if settings.cleanup_minutes.positive?
      rows
    end

    def changeover_title(previous, block)
      "転換（#{block_label(previous)} → #{block_label(block)}）"
    end

    def block_label(block)
      block.band? ? block.band.name : "セッション"
    end

    def break_note(required_ids)
      return "" if required_ids.nil?

      names = customer_names(required_ids)
      names.empty? ? "ドラムの連続を区切る休憩" : "ドラム：#{names.join('・')}さんの連続を区切る休憩"
    end

    def missing_break_message(required_ids)
      names = customer_names(required_ids)
      who = names.empty? ? "同じドラマー" : "ドラム：#{names.join('・')}さん"
      "ここで休憩が必要です（#{who}が6曲以上続きます）。休憩回数を増やして再計算してください。"
    end

    def block_attrs(block)
      return session_attrs(block.songs.first) unless block.band?

      band = block.band
      titles = block.songs.each_with_index.map { |song, index| "#{index + 1}. #{song_title(song)}" }
      notes = []
      notes << UNREGISTERED_LABEL if block.songs.empty?
      if block.warning_drummer_ids.any?
        names = customer_names(block.warning_drummer_ids)
        notes << "要確認：バンド内でドラム（#{names.join('・').presence || '同じドラマー'}）が6曲以上続きます。バンドを分けるか曲を見直してください。"
      end
      {
        title: ["🎸 #{band.name}", *titles].join("\n"),
        drummer: band.member_for(PerformanceOrderSuggester::DRUMS)&.label.presence || NONE,
        bassist: band.member_for(PerformanceOrderSuggester::BASS)&.label.presence || NONE,
        note: notes.join("\n")
      }
    end

    def session_attrs(song)
      {
        title: song_title(song),
        drummer: session_part_names(song, PerformanceOrderSuggester::DRUMS),
        bassist: session_part_names(song, PerformanceOrderSuggester::BASS),
        note: ""
      }
    end

    def session_part_names(song, part)
      join_parts = song.join_parts.select do |join_part|
        PerformanceHistory::PartNameNormalizer.normalize(join_part.join_part_name) == part
      end
      return NONE if join_parts.empty?

      names = join_parts.flat_map { |join_part| join_part.customers.reject(&:is_deleted).map(&:name) }.uniq
      names.presence&.join("・") || "募集中"
    end

    def song_title(song)
      [song.song_name, song.artist_name.presence].compact.join(" / ")
    end

    def customer_names(ids)
      @customers_by_id ||= @songs.flat_map do |song|
        song.join_parts.flat_map(&:customers) + Array(song.event_band&.members).filter_map(&:customer)
      end.index_by(&:id)
      Array(ids).filter_map { |id| @customers_by_id[id]&.name }
    end
  end
end
