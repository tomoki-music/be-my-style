module Events
  # イベント詳細「タイムスケジュール作成」の進行表。画面のプレビューとExcel(TimeScheduleXlsx)は、
  # どちらもこのクラスの summary_lines と table_rows をそのまま使うので、時刻・合計が必ず一致する。
  #
  # 出演枠:
  # - セッション: 成立した曲(Song#established?)1曲ずつ。1曲の持ち時間に曲間の入れ替えも含める。
  # - バンド: 1組を1枠。曲数に関係なくバンドの持ち時間で数え、枠の中に曲名を並べる。
  #   出演曲が未登録のバンドも1枠確保して「出演曲未登録」と書く(曲のあるバンドと二重には数えない)。
  # - 曲順は PerformanceOrderSuggester(ドラム → ベース → 元の曲順)。未登録バンドは曲が分からないので末尾に置く。
  # - 主催者が「出演順を編集」で順番を指定した場合(settings.order)は、その順番を優先する。指定は今の出演枠と
  #   過不足なく一致しなければならず、ずれていれば OrderMismatch を投げる(枠を落としたまま進行表を作らない)。
  #   ドラムの連続を区切る休憩・「要確認」の判定は、指定された順番のまま PerformanceOrderSuggester#arrange で行う。
  #
  # 時間: 開始時刻から 準備 → 出演枠(+転換・休憩) → 片付け の順に積み上げる。
  # - 転換は、バンド同士・バンドとセッションが切り替わる箇所に1回ずつ(休憩をはさむ場合も1回、休憩の後に置く)。
  # - 休憩は指定回数を出演枠の区切りに置く。ドラマーの連続を区切るのに必要な位置 → 同じドラマーが5曲続いた位置
  #   → 時間が均等になる位置 の順。必要な休憩が回数で足りない位置は「要確認」の行で知らせる。
  # - 終了時刻を超えても曲を省いたり持ち時間を縮めたりはせず、超過分を表示するだけにする。
  #
  # 演奏メンバー(settings.members → TimeScheduleMembers):
  # - セッション枠は曲ではなく演奏回(Performance)。「2人採用・2回演奏」を選んだ曲は「1回目」「2回目」の2枠になり、
  #   それぞれにセッション1曲分の時間を計上する。おまかせ順・休憩の判定は各回に採用したドラム・ベースで行う。
  # - 回数が変わった曲の出演順の指定は、他の枠の順番を保ったまま自動で合わせる(2回→1回は1回目の位置に残し、
  #   1回→2回は元の位置に1回目・2回目を続けて置く)。
  # - 未確定の担当者は採用済みとして出さず、担当欄に「要調整（候補：…）」、メモ欄に「要調整：…」と書く。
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

      # 出演順の指定(settings.order)で使う枠の識別子。
      def token
        band? ? "b#{band.id}" : performance.token
      end

      # セッション枠の演奏回(TimeScheduleMembers::Performance)。
      def performance
        songs.first unless band?
      end
    end

    # 「出演順を編集」の一覧の1行。
    Slot = Struct.new(:token, :kind, :title, :detail, keyword_init: true)

    # 指定された出演順が今の出演枠と一致しない。problems は画面に出す説明、reconciled_order は
    # 指定の順番を保ったまま今の枠に合わせた順番(無くなった枠を除き、増えた枠を末尾に足す)。
    class OrderMismatch < StandardError
      attr_reader :problems, :reconciled_order

      def initialize(problems, reconciled_order)
        @problems = problems
        @reconciled_order = reconciled_order
        super(problems.join(" "))
      end
    end

    Row = Struct.new(:kind, :number, :start_minute, :end_minute, :title, :drummer, :bassist, :note, keyword_init: true) do
      def minutes
        end_minute - start_minute if start_minute && end_minute
      end

      def warning?
        kind == :notice || note.to_s.start_with?("要確認", TimeScheduleMembers::PENDING)
      end
    end

    attr_reader :settings, :rows, :default_order, :members

    # 進行表に載る曲(バンド曲すべてと成立したセッション曲)と、イベントの全曲。演奏メンバーの候補にも使う。
    def self.load_songs(event, now: Time.current)
      all_songs = event.songs.includes(join_parts: [:customers, { join_part_customers: :customer }],
                                       event_band: { members: :customer }).to_a.uniq(&:id)
      [all_songs.select { |song| song.band_performance? || song.established?(now: now) }, all_songs]
    end

    def self.members_for(event, settings, now: Time.current)
      songs, all_songs = load_songs(event, now: now)
      TimeScheduleMembers.new(songs, settings.members, all_songs: all_songs)
    end

    def initialize(event, settings, now: Time.current)
      raise ArgumentError, "invalid settings" unless settings.valid?

      @event = event
      @settings = settings
      # バンド曲はバンド枠として必ず載せ、セッション曲は成立した曲だけ(演奏リスト成立曲のみ版と同じ判定)。
      @songs, all_songs = self.class.load_songs(event, now: now)
      @members = TimeScheduleMembers.new(@songs, settings.members, all_songs: all_songs)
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

    def manual_order?
      settings.manual_order?
    end

    # 演奏回数が変わった曲に合わせて、指定された出演順を自動で直したか。
    def order_adapted?
      @order_adapted
    end

    # 今の進行表の出演順(手動順なら回数変更に合わせた後の指定)。
    def order_tokens
      @blocks.map(&:token)
    end

    # 今の進行表の出演順(「出演順を編集」の初期表示)。
    def slots
      @blocks.map { |block| slot_for(block) }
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
        ["内訳", breakdown_label],
        (["出演順", "主催者が指定した順番"] if manual_order?),
        members_summary
      ].compact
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

    def members_summary
      return nil unless @members.any?

      pending = @members.pending_count
      text = "#{@members.adjustable_songs.size}曲で同じパートに複数のエントリーがあります"
      text += pending.positive? ? "（要調整#{pending}件：未確定の担当者は採用済みとして載せていません）" : "（調整済み）"
      ["演奏メンバー", text]
    end

    def session_label(count)
      doubles = @blocks.count { |block| block.kind == :session && block.performance.rounds == 2 && block.performance.round == 1 }
      doubles.positive? ? "セッション#{count}枠（#{doubles}曲は2回演奏）" : "セッション#{count}曲"
    end

    def breakdown_label
      session_count = @blocks.count { |block| block.kind == :session }
      band_count = @blocks.count(&:band?)
      band_text = settings.band_overrides? ? "バンド#{band_count}組（持ち時間は個別設定あり）" : "バンド#{band_count}組×#{settings.band_minutes}分"
      [
        "準備#{settings.prep_minutes}分",
        band_text,
        "#{session_label(session_count)}×#{settings.session_song_minutes}分",
        "転換#{changeover_count}回×#{settings.changeover_minutes}分",
        "休憩#{placed_break_count}回×#{settings.break_minutes}分",
        "片付け#{settings.cleanup_minutes}分"
      ].join("／")
    end

    def build
      items = @songs.flat_map { |song| song.band_performance? ? [song] : @members.performances_for(song) }
      @suggester = PerformanceOrderSuggester.new(items)
      @blocks, @required_breaks = group_blocks(@suggester.call)
      @blocks += @unregistered_bands.map { |band| Block.new(kind: :band, band: band, songs: [], warning_drummer_ids: []) }
      @default_order = @blocks.map(&:token)
      @order_adapted = false
      @blocks, @required_breaks = arrange_blocks(adapt_order(settings.order)) if settings.manual_order?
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

    # 指定された出演順で枠を並べる。バンドの曲順・持ち時間は枠の中で保つ。
    def arrange_blocks(order)
      verify_order!(order)
      by_token = @blocks.index_by(&:token)
      ordered = order.map { |token| by_token.fetch(token) }
      placements = @suggester.arrange(ordered.map(&:songs))
      required = {}
      blocks = ordered.each_with_index.map do |block, index|
        break_ids, entries = placements[index]
        required[index] = break_ids if break_ids && index.positive?
        warning_ids = entries.select(&:warning).flat_map { |entry| Array(entry.drummer_ids) }.uniq
        Block.new(kind: block.kind, band: block.band, songs: block.songs, warning_drummer_ids: warning_ids)
      end
      [blocks, required]
    end

    # 演奏回数を変えた曲の枠だけを今の回数に合わせる(他の枠の順番はそのまま)。
    # 2回→1回: 「s<ID>-1」「s<ID>-2」のうち先に出てくる位置に「s<ID>」を残す。1回→2回: 「s<ID>」の位置に1回目・2回目。
    def adapt_order(order)
      tokens_by_song = @default_order.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |token, index|
        match = token.match(/\As(\d+)(?:-\d)?\z/)
        index[match[1].to_i] << token if match
      end
      adapted = []
      order.each do |token|
        match = token.match(/\As(\d+)(?:-(\d))?\z/)
        current = match && tokens_by_song.key?(match[1].to_i) ? tokens_by_song[match[1].to_i] : nil
        if current.nil? || current.include?(token)
          adapted << token
        elsif current.size == 1 && match[2]
          adapted << current.first unless adapted.include?(current.first)
        elsif current.size == 2 && match[2].nil?
          adapted.concat(current - adapted)
        else
          adapted << token
        end
      end
      @order_adapted = adapted != order
      adapted
    end

    # 指定が今の出演枠と過不足なく一致するか(重複・欠落・別イベントや成立していない曲・編集中に増減した枠)。
    def verify_order!(order)
      labels = @blocks.to_h { |block| [block.token, slot_for(block).title] }
      duplicates = order.tally.select { |_, count| count > 1 }.keys
      unknown = order.uniq - @default_order
      missing = @default_order - order
      return if duplicates.empty? && unknown.empty? && missing.empty?

      problems = []
      problems << "同じ出演枠が2回以上指定されています：#{duplicates.map { |token| labels.fetch(token, token) }.join('、')}" if duplicates.any?
      problems << "今のイベントの出演枠ではない項目が#{unknown.size}件あります（削除された・成立しなくなった・別のイベントの枠など）。" if unknown.any?
      problems << "指定した出演順に入っていない出演枠があります：#{missing.map { |token| labels[token] }.join('、')}" if missing.any?
      reconciled = (order.uniq & @default_order) + missing
      raise OrderMismatch.new(problems, reconciled)
    end

    def slot_for(block)
      if block.band?
        detail = block.songs.empty? ? UNREGISTERED_LABEL : "#{block.songs.size}曲・#{settings.band_minutes_for(block.band)}分"
        Slot.new(token: block.token, kind: :band, title: "🎸 #{block.band.name}", detail: detail)
      else
        performance = block.performance
        detail = "セッション・ドラム：#{performance.part_label(PerformanceOrderSuggester::DRUMS)}"
        detail += "・ベース：#{performance.part_label(PerformanceOrderSuggester::BASS)}" if performance.rounds == 2
        Slot.new(token: block.token, kind: :session, title: performance_title(performance),
                 detail: detail)
      end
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
      advice = manual_order? ? "休憩回数を増やすか、出演順を見直して再計算してください。" : "休憩回数を増やして再計算してください。"
      "ここで休憩が必要です（#{who}が6曲以上続きます）。#{advice}"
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

    # 調整した曲だけ、内容欄の2行目に回ごとの全パートの担当を書く(ツインの2人もここで分かる)。
    def session_attrs(performance)
      title = performance_title(performance)
      title += "\n#{performance.member_line}" if performance.adjusted?
      {
        title: title,
        drummer: performance.part_label(PerformanceOrderSuggester::DRUMS),
        bassist: performance.part_label(PerformanceOrderSuggester::BASS),
        note: performance.pending_note.to_s
      }
    end

    # 「曲名（1回目） / アーティスト」(1回演奏なら曲名だけ)。
    def performance_title(performance)
      song = performance.song
      [song.song_name + performance.title_suffix, song.artist_name.presence].compact.join(" / ")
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
