# タイムスケジュール作成の「出演順・メンバー」一覧(app/views/public/event_time_schedules/_order_editor.html.haml)を、
# Excel(Events::TimeScheduleXlsx)の進行表と同じ並び [No., 開始, 終了, 分, 区分, 内容, パート…, 要確認・メモ] で読む。
#
# 一覧と Excel で意図して違う所は、比較する側で揃える:
# - 休憩の行: 一覧は「休憩①（10分）」と番号付きで出すので、内容は Excel と同じ「休憩」として読む。
# - 調整した曲: Excel は内容欄の2行目に「担当：…」を書くが、一覧はパートの欄だけに出す(二重に出さない)。
#   候補を選ぶ欄は、チェックの代わりに data-part-text(Excel の担当欄と同じ文)で読む。
#   Excel 側を excel_rows_for_lineup で揃えてから比べる。
module TimeScheduleLineupHelpers
  LINEUP_ROWS = ".time-schedule__lineup .time-schedule__lineup-row".freeze

  def lineup_doc(source)
    return source if source.is_a?(Nokogiri::XML::Node)

    Nokogiri::HTML(source.respond_to?(:html) ? source.html : source.to_s)
  end

  def lineup_headers(source)
    labels = lineup_doc(source).css(".time-schedule__lineup-head > span").map { |span| span.text.strip }
    parts = labels[(labels.index("曲名／バンド名") + 1)...labels.index("要確認・メモ")]
    [*Events::TimeSchedule::BASE_HEADERS, *parts, Events::TimeSchedule::MEMO_HEADER]
  end

  def lineup_rows(source)
    doc = lineup_doc(source)
    part_count = lineup_headers(doc).size - Events::TimeSchedule::BASE_HEADERS.size - 1
    doc.css(LINEUP_ROWS).map do |li|
      cell = ->(name) { li.at_css("[data-cell='#{name}']")&.text.to_s.strip }
      kind = cell.call("kind")
      title =
        if li["data-order-row"] == "break" then "休憩"
        else [cell.call("title"), *li.css(".time-schedule__lineup-songs > li").map { |song| song.text.strip }].join("\n")
        end
      # 候補を選ぶ欄(同じパートに候補が複数)は、Excel の担当欄と同じ文を data-part-text に持っている。
      parts = li.css("[data-cell='part']").map do |names|
        names["data-part-text"] || names.css(".time-schedule__lineup-name").map { |name| name.text.strip }.join("\n")
      end
      parts = Array.new(part_count, "") if parts.empty?
      memo = li.css("[data-cell='memo'] .time-schedule__lineup-memo-line").map { |line| line.text.strip }.join("\n")
      [cell.call("no"), cell.call("start"), cell.call("end"), cell.call("minutes"), kind, title, *parts, memo]
    end
  end

  # 出演枠(セッション・バンド)の内容の1行目。
  def lineup_slot_titles(source)
    lineup_rows(source).select { |cells| %w[セッション バンド].include?(cells[4]) }.map { |cells| cells[5].lines.first.chomp }
  end

  # 出演枠の行の担当を「Vo 名前・名前／Ba 名前」の1行にまとめる(パートがない欄「—」と空欄は除く)。
  def lineup_members_text(headers, cells)
    parts = headers[Events::TimeSchedule::BASE_HEADERS.size...-1]
    parts.zip(cells[Events::TimeSchedule::BASE_HEADERS.size...-1]).filter_map do |label, names|
      next if names.blank? || names == Events::TimeScheduleMembers::NONE

      "#{label} #{names.split("\n").join('・')}"
    end.join("／")
  end

  # 編集の後、一覧が今の内容で描き直される(予定時刻になる)まで待つ。
  def wait_for_lineup
    expect(page).to have_no_css(".time-schedule__lineup--loading", wait: 10)
  end

  # 行のパート part で採用している人。候補を選ぶ欄はチェック済みの候補、それ以外は表示している名前。
  # row は Nokogiri の要素か Capybara の要素(描き直しの途中で読まないよう、HTMLを一度に取り出して読む)。
  def lineup_part_names(row, part)
    row = Nokogiri::HTML.fragment(row[:outerHTML]) unless row.is_a?(Nokogiri::XML::Node)
    cell = row.at_css("[data-part='#{part}']")
    return [] if cell.nil?

    options = cell.css(".time-schedule__pick-option")
    return cell.css(".time-schedule__lineup-name").map { |name| name.text.strip } if options.empty?

    options.select { |option| option.at_css("input")["checked"] }.map { |option| option.at_css(".time-schedule__pick-name").text.strip }
  end

  # 「内容」が title の行の、パート part の欄に name があること(have_selector で再読み込みを待つ用)。
  def lineup_part_xpath(title, part, name)
    "//li[contains(@class, 'time-schedule__lineup-row')][.//*[@data-cell='title'][normalize-space(.)='#{title}']]" \
      "//*[@data-part='#{part}'][.//*[contains(@class, 'time-schedule__lineup-name')][normalize-space(.)='#{name}']]"
  end

  # 指(CDP のタッチ)で handle をつかみ、target の行の上端(edge: :top)か下端(:bottom)まで運ぶ。一覧の行はスマホ幅で縦に長いので、
  # target が画面外なら指を画面の端に置いて一覧の自動スクロール(time_schedule_order.js の edge())で近づけてから下ろす。
  # 使う spec 側に touch(type, x, y) と rect(element) があること。
  def touch_drag_to(handle, target, edge: :top, release: true)
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", handle.native)
    from = rect(handle.native)
    touch("touchStart", from["x"], from["y"])
    height = page.evaluate_script("window.innerHeight")
    zone = height * 0.15.clamp(64.0 / height, 140.0 / height)
    finger = from["y"]
    move = lambda do |to, steps|
      (1..steps).each do |step|
        touch("touchMove", from["x"], finger + ((to - finger) * step / steps.to_f))
        sleep 0.02
      end
      finger = to
    end
    Timeout.timeout(20) do
      loop do
        box = rect(target.native)
        wanted = edge == :top ? box["top"] + 4 : box["bottom"] - 4
        if wanted.between?(zone + 10, height - zone - 10)
          move.call(wanted, 6)
          break
        end
        move.call(wanted < zone + 10 ? 8 : height - 8, 4)
        sleep 0.05
      end
    end
    touch("touchEnd", 0, 0) if release
  end

  # Excel の進行表の行を、一覧と比べられる形にする(内容欄の「担当：」の行を除く)。
  def excel_rows_for_lineup(rows)
    title = Events::TimeSchedule::TITLE_COLUMN
    rows.map do |row|
      next row unless row[title].is_a?(String) && row[title].include?("\n担当：")

      row.dup.tap { |copy| copy[title] = copy[title].lines.map(&:chomp).reject { |line| line.start_with?("担当：") }.join("\n") }
    end
  end
end

RSpec.configure do |config|
  config.include TimeScheduleLineupHelpers, type: :request
  config.include TimeScheduleLineupHelpers, type: :system
end
