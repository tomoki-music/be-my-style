require "rails_helper"
require "zip"

# タイムスケジュール(.xlsx)の見た目に関わる配置。担当の列数(11〜13列)が変わっても、見出し・値・担当が同じ列にそろい、
# 上部の集計欄の見出しが全文読める幅に結合され、長い名前が多い行も最後の人まで入る高さになる。
RSpec.describe Events::TimeScheduleXlsx, "配置" do
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, event_start_time: Time.zone.local(2030, 1, 12, 17, 0),
                                                 event_end_time: Time.zone.local(2030, 1, 12, 22, 0),
                                                 event_entry_deadline: Time.zone.local(2030, 1, 5, 18, 0))
                .tap { |record| record.songs.each(&:destroy!) }
  end
  let(:people) do
    Hash.new do |hash, name|
      hash[name] = FactoryBot.create(:customer, name: name).tap do |customer|
        CommunityCustomer.find_or_create_by!(customer: customer, community: event.community)
      end
    end
  end
  let(:position) { [0] }
  let(:long_name) { "ベンジャミン・タカハシ・ヴァンデンベルグ" }

  def session_song(name, parts)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    parts.each do |part, names|
      join_part = FactoryBot.create(:join_part, song: song, join_part_name: part)
      names.each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
    end
    song
  end

  def schedule_for(members: {})
    params = Events::TimeScheduleSettings::DEFAULTS.merge(start_time: "17:00", end_time: "22:00", members: members)
    settings = Events::TimeScheduleSettings.from_params(event.reload, event.event_bands.order(:id).to_a, params)
    expect(settings.errors).to eq []
    Events::TimeSchedule.new(event, settings, now: Time.zone.local(2030, 1, 1, 12, 0))
  end

  # { "A1" => 値 }・行の高さ・列幅・結合範囲。セルは r 属性の位置で読む(空セルで列がずれないように)。
  def read(schedule)
    Zip::InputStream.open(StringIO.new(described_class.new(event, schedule).to_stream)) do |io|
      entries = {}
      while (entry = io.get_next_entry)
        entries[entry.name] = io.read
      end
      shared = Nokogiri::XML(entries["xl/sharedStrings.xml"]).remove_namespaces!.css("si").map { |si| si.css("t").map(&:text).join }
      sheet = Nokogiri::XML(entries["xl/worksheets/sheet1.xml"]).remove_namespaces!
      cells = sheet.css("sheetData c").to_h do |cell|
        value = cell.at_css("v")&.text
        [cell["r"], value && cell["t"] == "s" ? shared[value.to_i] : value.to_s]
      end
      heights = sheet.css("sheetData row").to_h { |row| [row["r"].to_i, row["ht"].to_f] }
      widths = sheet.css("cols col").map { |col| col["width"].to_f }
      return [cells, heights, widths, sheet.css("mergeCells mergeCell").map { |cell| cell["ref"] }]
    end
  end

  def row_values(cells, number, count)
    (0...count).map { |index| cells["#{Axlsx.col_ref(index)}#{number}"].to_s }
  end

  def header_row(cells)
    cells.find { |ref, value| value == "No." && ref.start_with?("A") }.first.delete("A").to_i
  end

  shared_examples "列がそろう" do |expected_headers|
    it "#{expected_headers.size}列: 見出し・値・担当が同じ列。集計欄は見出し A:C・値 D:最終列 で結合" do
      cells, _heights, widths, merged = read(schedule)
      count = expected_headers.size
      last = Axlsx.col_ref(count - 1)
      header = header_row(cells)

      expect(row_values(cells, header, count)).to eq expected_headers
      expect(widths.size).to eq count
      expect(widths.first).to eq 6
      schedule.table_rows.each_with_index do |values, index|
        expect(row_values(cells, header + 1 + index, count)).to eq values
      end
      expect(cells.keys.map { |ref| ref[/[A-Z]+/] }.uniq.map { |col| Axlsx.name_to_indices("#{col}1").first }.max).to eq count - 1

      schedule.summary_lines.each_with_index do |(label, value), index|
        number = 3 + index
        expect(cells.values_at("A#{number}", "D#{number}")).to eq [label, value]
        expect(merged).to include("A#{number}:C#{number}", "D#{number}:#{last}#{number}")
      end
      # 見出し(全角6文字=幅12)が結合後の A:C に収まる
      expect(widths.first(3).sum).to be >= schedule.summary_lines.map { |label, _| label.size * 2 + 2 }.max
    end
  end

  context "Vo〜Drだけ(11列)" do
    let(:schedule) do
      session_song("曲A", "Vocal" => ["ボーカル"], "Guitar" => ["ギター"], "Bass" => ["ベース"], "Drums" => ["ドラム"])
      schedule_for
    end

    include_examples "列がそろう", %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr 要確認・メモ]
  end

  context "Keyだけある(12列)" do
    let(:schedule) do
      session_song("曲A", "Vocal" => ["ボーカル"], "Drums" => ["ドラム"], "Keyboard" => ["鍵盤"])
      schedule_for
    end

    include_examples "列がそろう", %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr Key 要確認・メモ]
  end

  context "その他だけある(12列)" do
    let(:schedule) do
      session_song("曲A", "Vocal" => ["ボーカル"], "Drums" => ["ドラム"], "サックス" => ["佐藤"], "Other" => ["パーカス"])
      schedule_for
    end

    include_examples "列がそろう", %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr その他 要確認・メモ]

    it "標準外のパート名は「サックス：佐藤」、Otherは名前だけ" do
      cells, = read(schedule)
      header = header_row(cells)
      row = (header + 1..header + schedule.table_rows.size).find { |number| cells["F#{number}"].to_s.start_with?("曲A") }

      expect(cells["K#{row}"].split("\n")).to match_array %w[サックス：佐藤 パーカス]
    end
  end

  context "Keyとその他がある(13列)" do
    let(:schedule) do
      session_song("曲A", "Vocal" => ["ボーカル"], "Drums" => ["ドラム"], "Keyboard" => ["鍵盤"], "サックス" => ["佐藤"])
      schedule_for
    end

    include_examples "列がそろう", %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr Key その他 要確認・メモ]
  end

  it "長い名前を含むVo4人・Gt4人を採用しても、最後の人までセル内に入る高さになる" do
    vocals = ["ボーカル1", "ボーカル2", "ボーカル3", long_name]
    guitars = ["ギター1", "ギター2", "ギター3", "アレクサンドラ・ミヤモト・ローゼンバーグ"]
    song = session_song("四声曲", "Vocal" => vocals, "Guitar" => guitars, "Drums" => ["ドラム"])
    members = { song.id.to_s => {
      "Vocal" => { "mode" => "together", "picks" => vocals.map { |name| people[name].id.to_s } },
      "Guitar" => { "mode" => "together", "picks" => guitars.map { |name| people[name].id.to_s } }
    } }
    schedule = schedule_for(members: members)
    cells, heights, widths, = read(schedule)
    header = header_row(cells)
    row = (header + 1..header + schedule.table_rows.size).find { |number| cells["F#{number}"].to_s.start_with?("四声曲") }
    vo = schedule.headers.index("Vo")

    expect(cells["#{Axlsx.col_ref(vo)}#{row}"].split("\n")).to eq vocals
    expect(cells["#{Axlsx.col_ref(vo + 1)}#{row}"].split("\n")).to eq guitars
    # 長い名前(全角20文字=幅40)は Vo 列(幅14→1行12)で4行に折り返す。4人で 1+1+1+4=7行分以上の高さ
    lines = 3 + (long_name.size * 2.0 / (widths[vo] - 2)).ceil
    expect(lines).to eq 7
    expect(heights[row]).to be >= lines * 18
  end
end
