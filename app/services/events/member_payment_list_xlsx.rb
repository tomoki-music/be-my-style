require "axlsx"

module Events
  # 「メンバーリスト（集金用）」(.xlsx)。確認画面で確定した請求額(MemberPaymentList)を1人1行で載せる。
  # 金額は数値セル(円表示の書式)にし、行の合計と末尾の集金予定合計は SUM 式にする(当日に金額を直しても再集計される)。
  # 式には画面と同じ計算結果をキャッシュ値として入れる。集金チェック欄は当日記入用の空欄。
  # 名前・バンド名は利用者の入力なので、演奏リストと同じく式として解釈させない(escape_formulas)。
  class MemberPaymentListXlsx
    include XlsxFormatting

    SHEET_NAME = "メンバーリスト".freeze
    TITLE = "メンバーリスト（集金用）".freeze
    HEADERS = %w[名前 参加区分 バンド名 バンド請求額 セッション請求額 合計請求額 集金チェック].freeze
    HEADER_ROW = 4
    TOTAL_LABEL = "集金予定合計".freeze
    YEN_FORMAT = '#,##0"円"'.freeze

    def initialize(event, payment_list)
      raise ArgumentError, "payment list is not valid" unless payment_list.errors.empty?

      @event = event
      @list = payment_list
    end

    def filename
      xlsx_filename(@event, "メンバーリスト_集金用")
    end

    def to_stream
      package = Axlsx::Package.new
      package.use_shared_strings = true
      build_sheet(package.workbook)
      package.to_stream.read
    end

    private

    def note_text
      waiver = @list.waive_session_for_both? ? "無料（バンド分のみ請求）" : "通常どおり請求"
      "※ バンドとセッションの両方に出演する人のセッション参加費：#{waiver}。" \
        "金額はダウンロード時に確認画面で決めたもので、イベントの参加費設定や集金チェック票には反映されません。"
    end

    def build_sheet(workbook)
      styles = build_styles(workbook.styles)
      first_body_row = HEADER_ROW + 1
      last_body_row = HEADER_ROW + @list.lines.size

      workbook.add_worksheet(name: SHEET_NAME) do |sheet|
        sheet.escape_formulas = true

        sheet.add_row(["#{@event.event_name}【#{TITLE}】"], style: styles[:title], types: [:string], height: 32)
        sheet.add_row([event_date_label(@event)], style: styles[:date], types: [:string], height: 22)
        sheet.add_row([note_text], style: styles[:note], types: [:string], height: 30)
        sheet.add_row(HEADERS, style: styles[:header], types: [:string] * HEADERS.size, height: 24)

        @list.lines.each_with_index do |line, index|
          row_number = first_body_row + index
          stripe = index.odd? ? :stripe : :plain
          sheet.add_row(
            [line.name, line.kind_label, line.band_names.join("\n"), line.band_charge, line.session_charge,
             "=SUM(D#{row_number}:E#{row_number})", nil],
            style: [styles[:"#{stripe}_text"], styles[:"#{stripe}_center"], styles[:"#{stripe}_text"],
                    styles[:"#{stripe}_yen"], styles[:"#{stripe}_yen"], styles[:"#{stripe}_total"], styles[:"#{stripe}_check"]],
            types: [:string, :string, :string, :integer, :integer, nil, :string],
            escape_formulas: [true, true, true, false, false, false, true],
            formula_values: [nil, nil, nil, nil, nil, line.total_charge, nil],
            height: [line.band_names.size, 1].max * 18 + 8
          )
        end

        sum_range = ->(column) { @list.lines.empty? ? "0" : "SUM(#{column}#{first_body_row}:#{column}#{last_body_row})" }
        sheet.add_row(
          [TOTAL_LABEL, "", "", "=#{sum_range.call('D')}", "=#{sum_range.call('E')}", "=#{sum_range.call('F')}", nil],
          style: [styles[:total_label], styles[:total_label], styles[:total_label],
                  styles[:total_yen], styles[:total_yen], styles[:total_yen], styles[:total_label]],
          types: [:string, :string, :string, nil, nil, nil, :string],
          escape_formulas: [true, true, true, false, false, false, true],
          formula_values: [nil, nil, nil, @list.band_total, @list.session_total, @list.grand_total, nil],
          height: 26
        )
        total_row = sheet.rows.size

        %w[A1 A2 A3].each { |cell| sheet.merge_cells("#{cell}:G#{cell[1..]}") }
        sheet.merge_cells("A#{total_row}:C#{total_row}")
        sheet.column_widths(22, 12, 24, 14, 16, 14, 14)
        sheet.sheet_view.pane do |pane|
          pane.top_left_cell = "A#{HEADER_ROW + 1}"
          pane.state = :frozen
          pane.y_split = HEADER_ROW
        end
        sheet.page_setup.set(orientation: :portrait, paper_size: 9, fit_to_width: 1, fit_to_height: 0)
        sheet.print_options.horizontal_centered = true
        sheet.page_margins.set(left: 0.4, right: 0.4, top: 0.5, bottom: 0.5)
        workbook.add_defined_name("'#{SHEET_NAME}'!$#{HEADER_ROW}:$#{HEADER_ROW}",
                                  local_sheet_id: sheet.index, name: "_xlnm.Print_Titles")
      end
    end

    def build_styles(stylesheet)
      border = thin_border
      base = base_font
      wrap_left = { horizontal: :left, vertical: :center, wrap_text: true }
      wrap_center = { horizontal: :center, vertical: :center, wrap_text: true }
      right = { horizontal: :right, vertical: :center }

      styles = {
        title: stylesheet.add_style(base.merge(b: true, sz: 18, alignment: { vertical: :center })),
        date: stylesheet.add_style(base.merge(sz: 12, alignment: { vertical: :center })),
        note: stylesheet.add_style(base.merge(sz: 9, fg_color: "616161", alignment: { vertical: :center, wrap_text: true })),
        header: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_HEADER_FILL, border: border, alignment: wrap_center)),
        total_label: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_HEADER_FILL, border: border,
                                                     alignment: { horizontal: :right, vertical: :center })),
        total_yen: stylesheet.add_style(base.merge(b: true, bg_color: COLOR_HEADER_FILL, border: border,
                                                   format_code: YEN_FORMAT, alignment: right))
      }

      { plain: "FFFFFF", stripe: COLOR_STRIPE_FILL }.each do |stripe, fill|
        row_base = base.merge(bg_color: fill, border: border)
        styles[:"#{stripe}_text"] = stylesheet.add_style(row_base.merge(alignment: wrap_left))
        styles[:"#{stripe}_center"] = stylesheet.add_style(row_base.merge(alignment: wrap_center))
        styles[:"#{stripe}_yen"] = stylesheet.add_style(row_base.merge(format_code: YEN_FORMAT, alignment: right))
        styles[:"#{stripe}_total"] = stylesheet.add_style(row_base.merge(b: true, format_code: YEN_FORMAT, alignment: right))
        styles[:"#{stripe}_check"] = stylesheet.add_style(base.merge(bg_color: COLOR_INPUT_FILL, border: border))
      end
      styles
    end
  end
end
