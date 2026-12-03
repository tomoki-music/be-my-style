require "axlsx"

module Events
  # イベントの「演奏リスト」(.xlsx)。当日の進行表・共有資料として配る想定のため、
  # 会員情報は表示名(Customer#name / EventBandMember#label)だけを載せる。
  #
  # 曲順・募集判定・バンド出演曲の扱いはイベント詳細の楽曲表に合わせる:
  # - 曲順は Event#songs(position順)
  # - パート列への振り分けは PartNameNormalizer(詳細画面の normalized_join_parts_for_column と同じ)
  # - 現役参加者0人のパートは「募集中」(Song#recruiting_join_parts と同じ基準)、
  #   その曲に無いパートは「—」(募集対象外)
  # - バンド出演曲は固定メンバーだけを載せ、担当者のいないパートも「—」(一般募集はしない)
  # - 出演曲が1曲も無いバンド出演枠は、詳細画面には出るのに表から漏れないよう、表の末尾の
  #   「出演曲未登録のバンド枠」欄に1バンド1行で載せる。曲ではないので番号・時刻を付けず、
  #   成立判定・曲順おまかせ(ドラマー連続数・休憩目安)の対象にもしない。
  #
  # 出力は3種類(VARIANTS)。全曲 / 成立曲のみ(Song#established?。判定時刻は1回の出力で揃える) /
  # 曲順おまかせ(成立曲のみと同じ曲を Events::PerformanceOrderSuggester の順に並べた提案。保存済みの曲順・時刻は変えない)。
  #
  # 写真・音源の共有フォルダURLと曲ごとの演奏動画URLは対応するデータが無いため、手入力用の空欄にする
  # (Event#url は「参考URL」、Song#youtube_url は参考動画で、意味が違うので転用しない)。
  class PerformanceListXlsx
    SHEET_NAME = "演奏リスト".freeze
    VARIANTS = {
      "all" => { title: "演奏リスト（全曲）", file: "演奏リスト_全曲" },
      "established" => { title: "演奏リスト（成立曲のみ）", file: "演奏リスト_成立曲のみ" },
      "suggested" => { title: "演奏リスト（曲順おまかせ）", file: "演奏リスト_曲順おまかせ" }
    }.freeze
    BREAK_LABEL = "休憩目安".freeze
    UNREGISTERED_BANDS_LABEL = "出演曲未登録のバンド枠".freeze
    MIME_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet".freeze

    RECRUITING = "募集中".freeze
    NOT_RECRUITED = "—".freeze

    PART_COLUMNS = [
      ["Vocal", "Vo"],
      ["Guitar", "Gt"],
      ["Bass", "Ba"],
      ["Drums", "Dr"],
      ["Keyboard", "Key"]
    ].freeze
    OTHER_PART = "Other".freeze

    HEADER_ROW = 6
    WEEKDAYS = %w[日 月 火 水 木 金 土].freeze

    COLOR_TEXT = "1F1F1F".freeze
    COLOR_HEADER_FILL = "DCE6F2".freeze
    COLOR_STRIPE_FILL = "EFEFEF".freeze
    COLOR_INPUT_FILL = "FFF8E1".freeze
    COLOR_BORDER = "9E9E9E".freeze
    COLOR_RECRUITING = "C62828".freeze
    COLOR_MUTED = "9E9E9E".freeze
    COLOR_BREAK_FILL = "FFF3CD".freeze

    def self.call(event, variant: "all", now: Time.current)
      new(event, variant: variant, now: now).to_stream
    end

    def self.variant?(variant)
      VARIANTS.key?(variant.to_s)
    end

    def initialize(event, variant: "all", now: Time.current)
      raise ArgumentError, "unknown variant: #{variant}" unless self.class.variant?(variant)

      @event = event
      @variant = variant.to_s
      all_songs = event.songs.includes(join_parts: :customers, event_band: { members: :customer }).to_a.uniq(&:id)
      @songs = @variant == "all" ? all_songs : all_songs.select { |song| song.established?(now: now) }
      # 曲が1曲でもあるバンドは曲の行に載る(成立曲版で外れた場合も含め)ので、ここには入れない。
      band_ids_with_songs = all_songs.map(&:event_band_id).compact.to_set
      @unregistered_bands = event.event_bands.includes(members: :customer).reject { |band| band_ids_with_songs.include?(band.id) }
    end

    def filename
      "#{@event.event_name.to_s.gsub(%r{[\\/:*?"<>|\r\n]}, '_').strip}_#{VARIANTS[@variant][:file]}.xlsx"
    end

    def suggested?
      @variant == "suggested"
    end

    # 出力する行の並び。:song は曲、:break は休憩目安。
    def entries
      @entries ||=
        if suggested?
          PerformanceOrderSuggester.call(@songs)
        else
          @songs.map { |song| PerformanceOrderSuggester::Entry.new(kind: :song, song: song) }
        end
    end

    def to_stream
      package = Axlsx::Package.new
      package.use_shared_strings = true
      build_sheet(package.workbook)
      package.to_stream.read
    end

    # [列見出し, パート列キー] の並び。キーは JoinPart::NAME_OPTIONS の値か、
    # 正規化できない旧パート名(そのまま追加列にする)。
    def part_columns
      @part_columns ||= begin
        fixed = PART_COLUMNS.map { |key, label| [label, key] }
        extras = extra_part_names.map { |name| [name, name] }
        fixed + extras + [[OTHER_PART, OTHER_PART]]
      end
    end

    def headers
      ["No.", suggested? ? "元の開始時刻（参考）" : "演奏時間", "演奏曲目", *part_columns.map(&:first), "演奏動画URL"]
    end

    def rows
      number = 0
      entries.map do |entry|
        next break_row(entry) if entry.kind == :break

        song = entry.song
        number += 1
        [
          number.to_s,
          song.performance_start_time.to_s,
          song_title(song),
          *part_columns.map { |_label, key| part_cell(song, key) },
          ""
        ]
      end
    end

    # 出演曲未登録のバンド枠の行(1バンド1行)。曲番号・演奏時刻は空欄。
    def unregistered_band_rows
      @unregistered_bands.map do |band|
        ["", "", "🎸 バンド出演：#{band.name}", *part_columns.map { |_label, key| band_member_cell(band, key) }, ""]
      end
    end

    private

    def unregistered_band_section_row
      [UNREGISTERED_BANDS_LABEL, "", "", *part_columns.map { "" }, ""]
    end

    def break_row(entry)
      names = drummer_names(entry.drummer_ids)
      label = names.empty? ? BREAK_LABEL : "#{BREAK_LABEL}（ドラム：#{names.join('・')}さんが5曲連続）"
      # 行全体を結合して表示するため、文言は先頭セルに置く(曲番号は付けない)。
      [label, "", "", *part_columns.map { "" }, ""]
    end

    def drummer_names(ids)
      by_id = @songs.flat_map do |song|
        song.join_parts.flat_map(&:customers) + Array(song.event_band&.members).filter_map(&:customer)
      end.index_by(&:id)
      Array(ids).filter_map { |id| by_id[id]&.name }
    end

    def note_text
      base = "※ 会員はアプリ内の表示名で記載しています。「募集中」は参加者募集中のパート、「—」は募集対象外のパートです。"
      case @variant
      when "established"
        "#{base}成立した曲とバンド出演曲だけを、イベントの曲順で載せています。"
      when "suggested"
        "#{base}成立曲のみ版と同じ曲を、ドラマーの交代を抑え同じ人が6曲続かないように並べた提案です。" \
          "イベントに登録された曲順・開始時刻は変わりません。「元の開始時刻（参考）」は登録済みの時刻で、並べ替え後の予定ではありません。"
      else
        base
      end
    end

    # 「Cho」「Percussion」など、意味を一意に決められず固定列に寄せないパート名。
    # 参加者を落とさないよう、詳細画面には無い追加列として出す。
    def extra_part_names
      @songs.reject(&:band_performance?).flat_map do |song|
        song.join_parts.filter_map do |join_part|
          next if column_key_for(join_part)

          join_part.join_part_name.to_s.strip.presence
        end
      end.uniq
    end

    def column_key_for(join_part)
      PerformanceHistory::PartNameNormalizer.normalize(join_part.join_part_name)
    end

    def join_parts_for(song, key)
      song.join_parts.select do |join_part|
        (column_key_for(join_part) || join_part.join_part_name.to_s.strip) == key
      end
    end

    def part_cell(song, key)
      return band_part_cell(song, key) if song.band_performance?

      join_parts = join_parts_for(song, key)
      return NOT_RECRUITED if join_parts.empty?

      # 同じ列に複数パート(例: Guitar1/Guitar2)がある場合は、空き枠も1件ずつ「募集中」と並べる。
      join_parts.flat_map do |join_part|
        names = join_part.customers.reject(&:is_deleted).map(&:name)
        names.presence || [RECRUITING]
      end.uniq.join("\n")
    end

    def band_part_cell(song, key)
      band_member_cell(song.event_band, key)
    end

    def band_member_cell(band, key)
      band.member_for(key)&.label.presence || NOT_RECRUITED
    end

    def song_title(song)
      title = [song.song_name, song.artist_name.presence].compact.join(" / ")
      return title unless song.band_performance?

      "#{title}\n🎸 バンド出演：#{song.event_band.name}"
    end

    def event_date_label
      start_time = @event.event_start_time
      end_time = @event.event_end_time
      date = "#{start_time.year}年#{start_time.month}月#{start_time.day}日(#{WEEKDAYS[start_time.wday]})"
      time = "#{start_time.strftime('%H:%M')}〜#{end_time&.strftime('%H:%M')}"
      "開催日：#{date} #{time}　会場：#{@event.place}"
    end

    def build_sheet(workbook)
      styles = build_styles(workbook.styles)
      column_count = headers.size
      last_column = Axlsx.col_ref(column_count - 1)
      url_column_index = column_count - 1

      workbook.add_worksheet(name: SHEET_NAME) do |sheet|
        sheet.escape_formulas = true

        sheet.add_row(["#{@event.event_name}【#{VARIANTS[@variant][:title]}】"], style: styles[:title], types: [:string], height: 36)
        sheet.add_row([event_date_label], style: styles[:date], types: [:string], height: 22)
        sheet.add_row(["写真・音源の共有フォルダURL（写真や音源ファイルはこちらにアップロードしてください）"],
                      style: styles[:share_label], types: [:string], height: 22)
        sheet.add_row([""] * column_count, style: styles[:input], types: [:string] * column_count, height: 26)
        sheet.add_row([note_text], style: styles[:note], types: [:string], height: suggested? ? 30 : 18)
        sheet.add_row(headers, style: styles[:header], types: [:string] * column_count, height: suggested? ? 38 : 24)

        song_index = 0
        break_row_numbers = []
        rows.each_with_index do |values, row_index|
          if entries[row_index].kind == :break
            sheet.add_row(values, style: styles[:break], types: [:string] * column_count, height: 22)
            break_row_numbers << HEADER_ROW + row_index + 1
            next
          end

          stripe = song_index.odd? ? :stripe : :plain
          song_index += 1
          cell_styles = values.each_with_index.map do |value, column_index|
            body_style(styles, stripe, value, column_index, url_column_index)
          end
          sheet.add_row(values, style: cell_styles, types: [:string] * column_count, height: row_height(values))
        end

        section_row_numbers = []
        if @unregistered_bands.any?
          sheet.add_row(unregistered_band_section_row, style: styles[:section], types: [:string] * column_count, height: 22)
          section_row_numbers << sheet.rows.size
          unregistered_band_rows.each_with_index do |values, band_index|
            stripe = band_index.odd? ? :stripe : :plain
            cell_styles = values.each_with_index.map do |value, column_index|
              body_style(styles, stripe, value, column_index, url_column_index)
            end
            sheet.add_row(values, style: cell_styles, types: [:string] * column_count, height: row_height(values))
          end
        end

        %w[A1 A2 A3 A4 A5].each { |cell| sheet.merge_cells("#{cell}:#{last_column}#{cell[1..]}") }
        (break_row_numbers + section_row_numbers).each do |row_number|
          sheet.merge_cells("A#{row_number}:#{last_column}#{row_number}")
        end
        sheet.column_widths(*column_widths)
        sheet.sheet_view.pane do |pane|
          pane.top_left_cell = "A#{HEADER_ROW + 1}"
          pane.state = :frozen
          pane.y_split = HEADER_ROW
        end
        sheet.page_setup.set(orientation: :landscape, paper_size: 9, fit_to_width: 1, fit_to_height: 0)
        sheet.print_options.horizontal_centered = true
        sheet.page_margins.set(left: 0.4, right: 0.4, top: 0.5, bottom: 0.5)
        workbook.add_defined_name("'#{SHEET_NAME}'!$#{HEADER_ROW}:$#{HEADER_ROW}",
                                  local_sheet_id: sheet.index, name: "_xlnm.Print_Titles")
      end
    end

    def body_style(styles, stripe, value, column_index, url_column_index)
      kind =
        if column_index <= 1 then :center
        elsif column_index == 2 then :song
        elsif column_index == url_column_index then :text
        elsif value == RECRUITING then :recruiting
        elsif value == NOT_RECRUITED then :not_recruited
        else :member
        end
      styles[:"#{stripe}_#{kind}"]
    end

    def column_widths
      [6, suggested? ? 14 : 10, 34, *part_columns.map { 15 }, 32]
    end

    # 折り返し表示の行数に合わせて行の高さを決める(xlsxは開いた側で自動調整されないことがあるため)。
    def row_height(values)
      widths = column_widths
      lines = values.each_with_index.map do |value, index|
        capacity = [widths[index] - 2, 1].max
        value.to_s.split("\n").sum do |line|
          display_width = line.each_char.sum { |char| char.ascii_only? ? 1 : 2 }
          [(display_width.to_f / capacity).ceil, 1].max
        end
      end.max
      [lines, 1].max * 18 + 8
    end

    def build_styles(stylesheet)
      border = { style: :thin, color: COLOR_BORDER }
      base = { font_name: "Arial", fg_color: COLOR_TEXT, sz: 11 }
      wrap_left = { horizontal: :left, vertical: :center, wrap_text: true }
      wrap_center = { horizontal: :center, vertical: :center, wrap_text: true }

      styles = {
        title: stylesheet.add_style(base.merge(b: true, sz: 22, alignment: { vertical: :center })),
        date: stylesheet.add_style(base.merge(sz: 12, alignment: { vertical: :center })),
        share_label: stylesheet.add_style(base.merge(b: true, sz: 12, alignment: { vertical: :center })),
        input: stylesheet.add_style(base.merge(sz: 12, bg_color: COLOR_INPUT_FILL, border: border,
                                               alignment: { vertical: :center })),
        note: stylesheet.add_style(base.merge(sz: 9, fg_color: "616161", alignment: { vertical: :center, wrap_text: true })),
        section: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_HEADER_FILL, border: border,
                                                 alignment: { horizontal: :left, vertical: :center })),
        break: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_BREAK_FILL, border: border, alignment: wrap_center)),
        header: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_HEADER_FILL, border: border, alignment: wrap_center))
      }

      { plain: "FFFFFF", stripe: COLOR_STRIPE_FILL }.each do |stripe, fill|
        row_base = base.merge(bg_color: fill, border: border)
        styles[:"#{stripe}_center"] = stylesheet.add_style(row_base.merge(alignment: wrap_center))
        styles[:"#{stripe}_song"] = stylesheet.add_style(row_base.merge(b: true, alignment: wrap_left))
        styles[:"#{stripe}_text"] = stylesheet.add_style(row_base.merge(alignment: wrap_left))
        styles[:"#{stripe}_member"] = stylesheet.add_style(row_base.merge(alignment: wrap_center))
        styles[:"#{stripe}_recruiting"] = stylesheet.add_style(row_base.merge(b: true, fg_color: COLOR_RECRUITING,
                                                                              alignment: wrap_center))
        styles[:"#{stripe}_not_recruited"] = stylesheet.add_style(row_base.merge(fg_color: COLOR_MUTED, alignment: wrap_center))
      end
      styles
    end
  end
end
