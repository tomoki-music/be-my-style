require "rails_helper"
require "zip"

# 休憩の位置の指定(schedule[breaks])と担当の列を、画面・調整案・ダウンロードしたExcelで確かめる。
RSpec.describe "タイムスケジュールの休憩の位置と担当の列", type: :request do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "休憩ライブ",
                                                 event_start_time: Time.zone.local(2030, 1, 12, 17, 0),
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
  let(:base_params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "30", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "1", cleanup_minutes: "15" }
  end

  def session_song(name, parts)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    parts.each do |part, names|
      join_part = FactoryBot.create(:join_part, song: song, join_part_name: part)
      Array(names).each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
    end
    song
  end

  before do
    event.community.update!(owner_id: owner.id)
    sign_in owner
  end

  def page_doc(params, extra = {})
    get public_event_time_schedule_path(event), params: { schedule: params }.merge(extra)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def summary_of(doc)
    doc.css(".time-schedule__summary-item").to_h { |item| [item.at_css("dt").text.strip, item.at_css("dd").text.strip] }
  end

  def headers_of(doc)
    lineup_headers(doc)
  end

  def preview_rows(doc)
    lineup_rows(doc)
  end

  def editor_rows(doc)
    doc.css(".time-schedule__order-list > [data-order-row]").map do |li|
      li["data-order-row"] == "break" ? [li.at_css("[data-break-title]").text.strip, li["data-break-manual"]] : li["data-token"]
    end
  end

  def form_params(doc)
    doc.css("#time-schedule-form input[type=hidden], #time-schedule-form input[type=time], #time-schedule-form input[type=number], #time-schedule-form select")
       .each_with_object({}) do |field, values|
      next if field["name"].blank?

      value = field.name == "select" ? field.at_css("option[selected]")&.[]("value").to_s : field["value"].to_s
      values[field["name"]] = value
    end
  end

  def query_of(link)
    Rack::Utils.parse_nested_query(URI(link["href"]).query)
  end

  # ダウンロードのリンク(画面と同じ経路)から .xlsx を取り、[全行, 結合セル] を返す。
  def download(doc)
    get doc.at_css(".time-schedule__download-button")["href"]
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq Events::XlsxFormatting::MIME_TYPE
    Zip::File.open_buffer(StringIO.new(response.body)) do |zip|
      shared = Nokogiri::XML(zip.read("xl/sharedStrings.xml")).remove_namespaces!.css("si").map { |si| si.css("t").map(&:text).join }
      sheet = Nokogiri::XML(zip.read("xl/worksheets/sheet1.xml")).remove_namespaces!
      rows = sheet.css("sheetData row").map do |row|
        row.css("c").map { |cell| (value = cell.at_css("v")&.text) && cell["t"] == "s" ? shared[value.to_i] : value.to_s }
      end
      return [rows, sheet.css("mergeCells mergeCell").map { |cell| cell["ref"] }]
    end
  end

  def excel_matches_preview(doc)
    rows, merged = download(doc)
    header_index = rows.index { |row| row.first(2) == %w[No. 開始] }
    expect(rows[header_index]).to eq headers_of(doc)
    expect(excel_rows_for_lineup(rows[(header_index + 1)..])).to eq preview_rows(doc)
    summary = rows[2...header_index].map { |row| row.values_at(0, 3) }.reject { |row| row.all?(&:blank?) }
    expect(summary.first(summary_of(doc).size)).to eq summary_of(doc).to_a
    last = Axlsx.col_ref(headers_of(doc).size - 1)
    summary_rows = (3..(2 + summary_of(doc).size)).flat_map { |number| ["A#{number}:C#{number}", "D#{number}:#{last}#{number}"] }
    expect(merged).to match_array(["A1:#{last}1", "A2:#{last}2", *summary_rows, "A#{header_index}:#{last}#{header_index}"])
    rows[(header_index + 1)..]
  end

  def around_break(rows)
    index = rows.index { |cells| cells[4] == "休憩" }
    [rows[index - 1].values_at(1, 2, 5), rows[index].values_at(1, 2), rows[index + 1].values_at(1, 2, 5)]
  end

  describe "同じDrのセッション6曲＋別のDrの曲" do
    let!(:songs) { (1..6).map { |number| session_song("D曲#{number}", "Vocal" => "ボーカル", "Drums" => "ドラムD") } }
    let!(:other) { session_song("別ドラム曲", "Vocal" => "ボーカル", "Drums" => "ドラムE") }
    let(:order) { [*songs, other].map { |song| "s#{song.id}" }.join(",") }

    it "休憩を5曲目の後・2曲目の後・6曲目の後に動かすと、要確認は6曲目の後だけ。終了予定は同じで、Excelの休憩の前後・時刻もプレビューと一致" do
      results = { 4 => "5曲目の後", 1 => "2曲目の後", 5 => "6曲目の後" }.to_h do |index, label|
        doc = page_doc(base_params.merge(order: order, breaks: "s#{songs[index].id}"))
        [label, [doc, excel_matches_preview(doc)]]
      end

      expect(results.transform_values { |doc, _| summary_of(doc)["終了予定"] }.values.uniq).to eq ["18:36"]
      expect(results.transform_values { |doc, _| summary_of(doc)["内訳"] }.values.uniq)
        .to eq ["準備15分／バンド0組×30分／セッション7曲×8分／転換0回×10分／休憩1回×10分／片付け15分"]
      expect(around_break(results["5曲目の後"][1])).to eq [%w[17:47 17:55 D曲5], %w[17:55 18:05], %w[18:05 18:13 D曲6]]
      expect(around_break(results["2曲目の後"][1])).to eq [%w[17:23 17:31 D曲2], %w[17:31 17:41], %w[17:41 17:49 D曲3]]
      expect(around_break(results["6曲目の後"][1])).to eq [%w[17:55 18:03 D曲6], %w[18:03 18:13], %w[18:13 18:21 別ドラム曲]]
      expect(results.transform_values { |_, rows| rows.count { |cells| cells[4] == "要確認" } })
        .to eq("5曲目の後" => 0, "2曲目の後" => 0, "6曲目の後" => 1)
      notice = results["6曲目の後"][1].index { |cells| cells[4] == "要確認" }
      expect(results["6曲目の後"][1][notice + 1][5]).to eq "D曲6"
    end

    it "一覧に休憩の行が出て、指定した休憩・おまかせ位置の休憩が分かる。フォーム・Excelのリンクに休憩の位置が入る" do
      auto = page_doc(base_params.merge(order: order))
      expect(editor_rows(auto)).to eq [*songs.first(5).map { |song| "s#{song.id}" }, ["休憩①（10分）", "0"], "s#{songs[5].id}", "s#{other.id}"]
      expect(form_params(auto)).not_to have_key("schedule[breaks]")
      expect(auto.at_css(".time-schedule__breaks-reset")).to be_present

      manual = page_doc(base_params.merge(order: order, breaks: "s#{songs[1].id}"))
      expect(editor_rows(manual)).to eq ["s#{songs[0].id}", "s#{songs[1].id}", ["休憩①（10分）", "1"], *songs[2..].map { |song| "s#{song.id}" }, "s#{other.id}"]
      expect(form_params(manual)["schedule[breaks]"]).to eq "s#{songs[1].id}"
      expect(query_of(manual.at_css(".time-schedule__download-button")).dig("schedule", "breaks")).to eq "s#{songs[1].id}"
      expect(summary_of(manual)["休憩の位置"]).to eq "主催者が指定した位置"
      expect(manual.at_css(".time-schedule__order-mode").text).to eq "主催者が指定した順番／休憩は主催者が指定した位置"
    end

    it "「休憩をおまかせ位置に戻す」は出演順を保ったまま休憩だけ戻す。「この内容で再計算」の値が空なら設定フォームの出演順のまま" do
      reversed = [other, *songs.reverse].map { |song| "s#{song.id}" }.join(",")
      doc = page_doc(base_params.merge(order: reversed, breaks: "s#{songs[3].id}"), breaks_reset: "1")

      expect(summary_of(doc)["出演順"]).to eq "主催者が指定した順番"
      expect(summary_of(doc)).not_to have_key("休憩の位置")
      expect(editor_rows(doc).reject { |row| row.is_a?(Array) }).to eq reversed.split(",")
      expect(doc.at_css(".time-schedule__order-notice").text).to include("休憩をおまかせ位置に戻して再計算しました")

      kept = page_doc(base_params.merge(order: reversed, breaks: "s#{songs[3].id}"), order_edit: "")
      expect(editor_rows(kept).reject { |row| row.is_a?(Array) }).to eq reversed.split(",")
      expect(form_params(kept)["schedule[breaks]"]).to eq "s#{songs[3].id}"
      expect(kept.at_css(".time-schedule__order-notice").text).to eq "指定した出演順・休憩の位置で再計算しました。"
    end

    it "時間の調整案の適用・取消でも休憩の位置を引き継ぎ、Excelも同じ" do
      params = base_params.merge(end_time: "18:20", order: order, breaks: "s#{songs[1].id}")
      doc = page_doc(params, adjust: "show")
      plan = doc.at_css(".time-schedule__plan:not([data-plan='reserve'])")
      expect(plan).to be_present

      applied = page_doc(params, adjust: "show", apply_plan: plan["data-plan"], adjust_base: doc.at_css("#adjust_base")["value"])
      expect(applied.at_css(".time-schedule__adjust-applied")).to be_present
      expect(form_params(applied)["schedule[breaks]"]).to eq "s#{songs[1].id}"
      expect(around_break(excel_matches_preview(applied))[0][2]).to eq "D曲2"

      revert = query_of(applied.at_css(".time-schedule__revert"))
      expect(revert.dig("schedule", "breaks")).to eq "s#{songs[1].id}"
      reverted = page_doc(revert["schedule"], adjust: "show")
      expect(summary_of(reverted)["終了予定"]).to eq summary_of(doc)["終了予定"]
      expect(around_break(excel_matches_preview(reverted))[0][2]).to eq "D曲2"
    end
  end

  it "休憩0回・休憩2回(1回だけ指定)もプレビューとExcelが一致する" do
    songs = (1..4).map { |number| session_song("曲#{number}", "Vocal" => "ボーカル#{number}", "Drums" => "ドラム#{number}") }
    none = page_doc(base_params.merge(break_count: "0"))
    expect(editor_rows(none).grep(Array)).to eq []
    expect(none.at_css(".time-schedule__breaks-reset")).to be_nil
    expect(excel_matches_preview(none).count { |cells| cells[4] == "休憩" }).to eq 0

    two = page_doc(base_params.merge(break_count: "2", breaks: "s#{songs[0].id},*"))
    expect(editor_rows(two).grep(Array)).to eq [["休憩①（10分）", "1"], ["休憩②（10分）", "0"]]
    rows = excel_matches_preview(two)
    expect(rows.count { |cells| cells[4] == "休憩" }).to eq 2
    expect(rows[rows.index { |cells| cells[5] == "曲1" } + 1][4]).to eq "休憩"
  end

  describe "担当の列" do
    let!(:plain) do
      session_song("調整不要曲", "Vocal" => "ボーカル", "Guitar" => "ギター", "Bass" => "ベース", "Drums" => "ドラム")
    end
    let!(:chorus) do
      session_song("三声曲", "Vocal" => %w[ボーカル1 ボーカル2 ボーカル3 とても長い名前のボーカリスト四人目], "Guitar" => "ギター",
                          "Bass" => "ベース", "Drums" => %w[ドラム1 ドラム2])
    end
    let!(:band_song) { FactoryBot.create(:song, event: event, song_name: "バンド曲", position: position[0] += 1) }
    let!(:band) do
      event.event_bands.create!(name: "固定バンド", selected_song_ids: [band_song.id]).tap do |record|
        record.members.create!(part_name: "Vocal", customer: people["バンドVo"])
        record.members.create!(part_name: "Drums", customer: people["バンドDr"])
      end
    end
    let(:members) do
      { chorus.id.to_s => {
        "Vocal" => { "mode" => "together", "picks" => %w[ボーカル1 ボーカル2 ボーカル3].map { |name| people[name].id.to_s } },
        "Drums" => { "mode" => "double", "first" => people["ドラム1"].id.to_s, "second" => people["ドラム2"].id.to_s }
      } }
    end

    def parts_of(rows, headers, title)
      cells = rows.find { |row| row[5].lines.first.chomp == title }
      headers.zip(cells).to_h.slice("Vo", "Gt", "Ba", "Dr", "Key", "その他")
    end

    it "調整不要の曲・Vo3人の2回演奏・バンドの固定メンバーがExcelとプレビューで一致し、出演順と休憩を動かしても担当がついていく" do
      doc = page_doc(base_params.merge(members: members))
      headers = headers_of(doc)
      expect(headers).to eq %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr 要確認・メモ]
      rows = excel_matches_preview(doc)
      expect(parts_of(rows, headers, "調整不要曲")).to eq("Vo" => "ボーカル", "Gt" => "ギター", "Ba" => "ベース", "Dr" => "ドラム")
      expect(parts_of(rows, headers, "三声曲（1回目）")).to eq("Vo" => "ボーカル1\nボーカル2\nボーカル3", "Gt" => "ギター", "Ba" => "ベース", "Dr" => "ドラム1")
      expect(parts_of(rows, headers, "三声曲（2回目）")).to eq("Vo" => "ボーカル1\nボーカル2\nボーカル3", "Gt" => "ギター", "Ba" => "ベース", "Dr" => "ドラム2")
      expect(parts_of(rows, headers, "🎸 固定バンド")).to eq("Vo" => "バンドVo", "Gt" => "—", "Ba" => "—", "Dr" => "バンドDr")
      expect(rows.select { |row| %w[準備 転換 休憩 片付け].include?(row[4]) }.map { |row| row[6..9] }.flatten.uniq).to eq [""]
      # 候補が複数いるパートは候補ごとに1行で、採用した人にチェック。各欄にパート名も付ける(スマホ幅ではこれを見出しにする)。
      chorus_row = doc.css(".time-schedule__lineup-row").find { |li| li.at_css("[data-cell='title']").text == "三声曲（1回目）" }
      checked = chorus_row.css("[data-part='Vo'] .time-schedule__pick-option").select { |option| option.at_css("input[checked]") }
      expect(checked.map { |option| option.at_css(".time-schedule__pick-name").text }).to eq %w[ボーカル1 ボーカル2 ボーカル3]
      plain_row = doc.css(".time-schedule__lineup-row").find { |li| li.at_css("[data-cell='title']").text == "調整不要曲" }
      expect(plain_row.css(".time-schedule__lineup-part").map { |part| part.text.squish }).to eq ["Vo ボーカル", "Gt ギター", "Ba ベース", "Dr ドラム"]

      order = ["s#{chorus.id}-2", "b#{band.id}", "s#{plain.id}", "s#{chorus.id}-1"].join(",")
      moved = page_doc(base_params.merge(members: members, order: order, breaks: "b#{band.id}"))
      moved_rows = excel_matches_preview(moved)
      expect(moved_rows.select { |row| %w[セッション バンド 休憩 転換].include?(row[4]) }.map { |row| row[5].lines.first.chomp })
        .to eq ["三声曲（2回目）", "転換（セッション → 固定バンド）", "🎸 固定バンド", "休憩", "転換（固定バンド → セッション）", "調整不要曲", "三声曲（1回目）"]
      %w[調整不要曲 三声曲（1回目） 三声曲（2回目） 🎸\ 固定バンド].each do |title|
        expect(parts_of(moved_rows, headers, title)).to eq parts_of(rows, headers, title)
      end
      expect(summary_of(moved)["終了予定"]).to eq summary_of(page_doc(base_params.merge(members: members, order: order)))["終了予定"]
    end

    it "Key・その他・要調整がいると列が増え、時刻・見出し・結合セルの位置もプレビューと一致する" do
      session_song("鍵盤曲", "Vocal" => "ボーカル", "Guitar" => "ギター", "Bass" => "ベース", "Drums" => "ドラム",
                          "Keyboard" => "鍵盤", "サックス" => "佐藤")
      doc = page_doc(base_params)
      headers = headers_of(doc)
      expect(headers).to eq %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr Key その他 要確認・メモ]
      rows = excel_matches_preview(doc)
      expect(parts_of(rows, headers, "鍵盤曲")).to include("Key" => "鍵盤", "その他" => "サックス：佐藤")
      expect(parts_of(rows, headers, "調整不要曲")).to include("Key" => "—", "その他" => "—")
      expect(parts_of(rows, headers, "三声曲")).to include("Vo" => "要調整（候補：ボーカル1・ボーカル2・ボーカル3・とても長い名前のボーカリスト四人目）",
                                                       "Dr" => "要調整（候補：ドラム1・ドラム2）")
      expect(doc.css(".time-schedule__lineup [data-part] .time-schedule__pick--pending").size).to eq 2
    end
  end
end
