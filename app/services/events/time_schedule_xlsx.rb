require "axlsx"

module Events
  # タイムスケジュール(.xlsx)。画面のプレビューと同じ Events::TimeSchedule の summary_lines / table_rows を
  # そのまま書き出すので、時刻・合計はプレビューと一致する。会員は表示名だけを載せる。
  # 担当の列(Vo・Gt・Ba・Dr と、いるときだけ Key・その他)の数で列数が変わるので、幅・結合範囲は headers から決める。
  class TimeScheduleXlsx
    include XlsxFormatting

    SHEET_NAME = "タイムスケジュール".freeze
    FILE_SUFFIX = "タイムスケジュール".freeze
    COLOR_WARNING = "C62828".freeze
    COLOR_BREAK_FILL = "FFF3CD".freeze
    COLOR_SUB_FILL = "F5F5F5".freeze
    BASE_WIDTHS = [6, 8, 8, 6, 12, 40].freeze
    PART_WIDTHS = { "Other" => 20 }.freeze
    PART_WIDTH = 14
    MEMO_WIDTH = 36
    # 上部の集計欄。見出しは No.〜終了(A:C)を結合して全文読めるようにし、値は所要(D)から最後の列までを結合する。
    # No. 列は進行表のためにコンパクトなまま。
    SUMMARY_LABEL_SPAN = 3

    def initialize(event, schedule)
      @event = event
      @schedule = schedule
    end

    def filename
      xlsx_filename(@event, FILE_SUFFIX)
    end

    def to_stream
      package = Axlsx::Package.new
      package.use_shared_strings = true
      build_sheet(package.workbook)
      package.to_stream.read
    end

    private

    def build_sheet(workbook)
      styles = build_styles(workbook.styles)
      headers = @schedule.headers
      column_count = headers.size
      last_column = Axlsx.col_ref(column_count - 1)

      workbook.add_worksheet(name: SHEET_NAME) do |sheet|
        sheet.escape_formulas = true
        merged = []

        sheet.add_row(["#{@event.event_name}【タイムスケジュール】"], style: styles[:title], types: [:string], height: 36)
        merged << sheet.rows.size
        sheet.add_row([event_date_label(@event)], style: styles[:date], types: [:string], height: 22)
        merged << sheet.rows.size
        @schedule.summary_lines.each do |label, value|
          style = label == "余り／超過" && @schedule.remaining_minutes.negative? ? styles[:summary_warning] : styles[:summary_value]
          cells = [label, *Array.new(SUMMARY_LABEL_SPAN - 1), value, *Array.new(column_count - SUMMARY_LABEL_SPAN - 1)]
          cell_styles = [*[styles[:summary_label]] * SUMMARY_LABEL_SPAN, *[style] * (column_count - SUMMARY_LABEL_SPAN)]
          sheet.add_row(cells, style: cell_styles, types: [:string] * column_count, height: summary_height(value))
          number = sheet.rows.size
          sheet.merge_cells("A#{number}:#{Axlsx.col_ref(SUMMARY_LABEL_SPAN - 1)}#{number}")
          sheet.merge_cells("#{Axlsx.col_ref(SUMMARY_LABEL_SPAN)}#{number}:#{last_column}#{number}")
        end
        sheet.add_row([note_text], style: styles[:note], types: [:string], height: [wrapped_lines(note_text, column_widths.sum), 2].max * 14 + 4)
        merged << sheet.rows.size
        sheet.add_row(headers, style: styles[:header], types: [:string] * column_count, height: 24)
        header_row = sheet.rows.size

        @schedule.table_rows.each_with_index do |values, index|
          row = @schedule.rows[index]
          kind = row_style_kind(row)
          cell_styles = values.each_index.map { |column| styles[:"#{kind}_#{column_kind(column, row)}"] }

          sheet.add_row(values, style: cell_styles, types: [:string] * column_count, height: row_height(values))
        end

        merged.each { |number| sheet.merge_cells("A#{number}:#{last_column}#{number}") }
        sheet.column_widths(*column_widths)
        sheet.sheet_view.pane do |pane|
          pane.top_left_cell = "A#{header_row + 1}"
          pane.state = :frozen
          pane.y_split = header_row
        end
        sheet.page_setup.set(orientation: :landscape, paper_size: 9, fit_to_width: 1, fit_to_height: 0)
        sheet.print_options.horizontal_centered = true
        sheet.page_margins.set(left: 0.4, right: 0.4, top: 0.5, bottom: 0.5)
        workbook.add_defined_name("'#{SHEET_NAME}'!$#{header_row}:$#{header_row}",
                                  local_sheet_id: sheet.index, name: "_xlnm.Print_Titles")
      end
    end

    def note_text
      "※ 曲順・時刻はこのイベントの登録内容から作った提案で、イベントに登録された曲順・開始時刻は変わりません。" \
        "バンドは1組の持ち時間で数え、曲ごとの時刻は付けていません。会員はアプリ内の表示名で記載しています。"
    end

    def row_style_kind(row)
      case row.kind
      when :notice then :notice
      when :break then :break
      when :session, :band then :main
      else :sub
      end
    end

    def column_widths
      @column_widths ||= [*BASE_WIDTHS, *@schedule.part_columns.map { |key, _| PART_WIDTHS.fetch(key, PART_WIDTH) }, MEMO_WIDTH]
    end

    def column_kind(column, row)
      memo = @schedule.memo_column
      return :warning if column == memo && row.warning?
      return :warning if @schedule.part_cell(row, column)&.state == :pending
      return :text if [TimeSchedule::TITLE_COLUMN, memo].include?(column)

      :center
    end

    # 折り返した行数がいちばん多いセルに合わせる(長い名前・4人以上の採用でも切れないように)。
    def row_height(values)
      lines = values.each_with_index.map { |value, index| wrapped_lines(value, column_widths[index]) }.max
      [lines, 1].max * 18 + 8
    end

    def summary_height(value)
      [wrapped_lines(value, column_widths.drop(SUMMARY_LABEL_SPAN).sum), 1].max * 18 + 8
    end

    def wrapped_lines(value, width)
      capacity = [width - 2, 1].max
      value.to_s.split("\n").sum do |line|
        display_width = line.each_char.sum { |char| char.ascii_only? ? 1 : 2 }
        [(display_width.to_f / capacity).ceil, 1].max
      end
    end

    def build_styles(stylesheet)
      border = thin_border
      base = base_font
      wrap_left = { horizontal: :left, vertical: :center, wrap_text: true }
      wrap_center = { horizontal: :center, vertical: :center, wrap_text: true }

      styles = {
        title: stylesheet.add_style(base.merge(b: true, sz: 22, alignment: { vertical: :center })),
        date: stylesheet.add_style(base.merge(sz: 12, alignment: { vertical: :center })),
        summary_label: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_HEADER_FILL, border: border, alignment: wrap_left)),
        summary_value: stylesheet.add_style(base.merge(border: border, alignment: wrap_left)),
        summary_warning: stylesheet.add_style(base.merge(b: true, fg_color: COLOR_WARNING, border: border, alignment: wrap_left)),
        note: stylesheet.add_style(base.merge(sz: 9, fg_color: "616161", alignment: { vertical: :center, wrap_text: true })),
        header: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_HEADER_FILL, border: border, alignment: wrap_center))
      }
      fills = { main: "FFFFFF", sub: COLOR_SUB_FILL, break: COLOR_BREAK_FILL, notice: "FFFFFF" }
      fills.each do |kind, fill|
        row_base = base.merge(bg_color: fill, border: border)
        row_base = row_base.merge(b: true, fg_color: COLOR_WARNING) if kind == :notice
        styles[:"#{kind}_center"] = stylesheet.add_style(row_base.merge(alignment: wrap_center))
        styles[:"#{kind}_text"] = stylesheet.add_style(row_base.merge(alignment: wrap_left))
        styles[:"#{kind}_warning"] = stylesheet.add_style(row_base.merge(b: true, fg_color: COLOR_WARNING, alignment: wrap_left))
      end
      styles
    end
  end
end
