module Events
  # イベントの Excel 出力(演奏リスト・メンバーリスト)で共通の書式と、ファイル名に使えない文字の置き換え。
  module XlsxFormatting
    MIME_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet".freeze
    WEEKDAYS = %w[日 月 火 水 木 金 土].freeze

    COLOR_TEXT = "1F1F1F".freeze
    COLOR_HEADER_FILL = "DCE6F2".freeze
    COLOR_STRIPE_FILL = "EFEFEF".freeze
    COLOR_INPUT_FILL = "FFF8E1".freeze
    COLOR_BORDER = "9E9E9E".freeze

    module_function

    def xlsx_filename(event, suffix)
      "#{event.event_name.to_s.gsub(%r{[\\/:*?"<>|\r\n]}, '_').strip}_#{suffix}.xlsx"
    end

    def event_date_label(event)
      start_time = event.event_start_time
      end_time = event.event_end_time
      date = "#{start_time.year}年#{start_time.month}月#{start_time.day}日(#{WEEKDAYS[start_time.wday]})"
      time = "#{start_time.strftime('%H:%M')}〜#{end_time&.strftime('%H:%M')}"
      "開催日：#{date} #{time}　会場：#{event.place}"
    end

    def base_font
      { font_name: "Arial", fg_color: COLOR_TEXT, sz: 11 }
    end

    def thin_border
      { style: :thin, color: COLOR_BORDER }
    end
  end
end
