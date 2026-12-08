require "rails_helper"
require "zip"

RSpec.describe "タイムスケジュールの演奏メンバー(「出演順・メンバー」の候補のチェック)", type: :request do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:member) { FactoryBot.create(:customer, name: "一般メンバー") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "メンバー調整ライブ",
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
      changeover_minutes: "10", break_minutes: "10", break_count: "0", cleanup_minutes: "15" }
  end
  let!(:target) { song("曲D", "Vocal" => %w[ボーカル1 ボーカル2], "Drums" => %w[ドラム1 ドラム2], "Bass" => ["ベース"]) }
  let!(:other) { song("曲E", "Vocal" => ["ボーカル3"], "Drums" => ["ドラム3"], "Bass" => ["ベース"]) }
  let(:choices) do
    { target.id.to_s => { "Vocal" => { mode: "twin", first: people["ボーカル1"].id, second: people["ボーカル2"].id },
                          "Drums" => { mode: "double", first: people["ドラム1"].id, second: people["ドラム2"].id } } }
  end

  def song(name, parts)
    record = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    parts.each do |part, names|
      # 配列の配列は枠を分ける(例: [["ギター1"], ["ギター2"]] は Gt 2枠に1人ずつ)。
      (names.first.is_a?(Array) ? names : [names]).each do |slot_names|
        join_part = FactoryBot.create(:join_part, song: record, join_part_name: part)
        slot_names.each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
      end
    end
    record
  end

  before { event.community.update!(owner_id: owner.id) }

  def page_doc(params)
    get public_event_time_schedule_path(event), params: params
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def preview_rows(doc)
    lineup_rows(doc)
  end

  # 「出演順・メンバー」で内容が title の行。
  def lineup_row(doc, title)
    doc.css(".time-schedule__lineup-row").find { |li| li.at_css("[data-cell='title']")&.text == title }
  end

  # 行のパート label の採用欄: [[候補名, チェック済みか, 出演状況], ...]。
  def picks_of(row, label)
    row.css("[data-part='#{label}'] .time-schedule__pick-option").map do |option|
      [option.at_css(".time-schedule__pick-name").text, option.at_css("input")["checked"].present?,
       option.at_css(".time-schedule__pick-counts")&.text]
    end
  end

  def input_names(row, label)
    row.css("[data-part='#{label}'] input").map { |input| [input["type"], input["name"]] }.uniq
  end

  def xlsx_rows(binary)
    Zip::File.open_buffer(StringIO.new(binary)) do |zip|
      shared = Nokogiri::XML(zip.read("xl/sharedStrings.xml")).remove_namespaces!.css("si").map { |si| si.css("t").map(&:text).join }
      rows = Nokogiri::XML(zip.read("xl/worksheets/sheet1.xml")).remove_namespaces!.css("sheetData row").map do |row|
        row.css("c").map { |cell| (value = cell.at_css("v")&.text) && cell["t"] == "s" ? shared[value.to_i] : value.to_s }
      end
      header = rows.index { |row| row.first(2) == %w[No. 開始] }
      # 要約の後の注記(1セルだけの行)は除く。
      return [rows[2...header].map { |row| row.values_at(0, 3) }.select { |row| row.size == 2 && row.none?(&:blank?) }, rows[(header + 1)..]]
    end
  end

  it "権限の無い会員は、採用結果を付けても画面もExcelも一覧の描き直しも使えない" do
    sign_in member
    get public_event_time_schedule_path(event), params: { schedule: base_params.merge(members: choices) }
    expect(response).to redirect_to(public_event_path(event))
    get download_public_event_time_schedule_path(event), params: { schedule: base_params.merge(members: choices) }
    expect(response).to redirect_to(public_event_path(event))
    get lineup_public_event_time_schedule_path(event), params: { schedule: base_params.merge(members: choices) }
    expect(response).to redirect_to(public_event_path(event))
  end

  context "主催者" do
    before { sign_in owner }

    it "独立した「演奏メンバーを調整」「曲別・人別の一覧」は無く、候補が重なったパートだけ行内に候補とチェックを出す" do
      expect(page_doc({}).at_css("#time-schedule-members, [data-member-song], #time-schedule-overview")).to be_nil

      doc = page_doc(schedule: base_params)
      expect(doc.at_css("#time-schedule-members, #time-schedule-overview, [data-overview-open]")).to be_nil
      row = lineup_row(doc, "曲D")
      # Vo はチェック(何人でも)、Dr はラジオ(各回1人)。初期表示では誰も採用しない。
      expect(picks_of(row, "Vo")).to eq [["ボーカル1", false, "エントリー1曲 → 出演0曲"], ["ボーカル2", false, "エントリー1曲 → 出演0曲"]]
      expect(picks_of(row, "Dr")).to eq [["ドラム1", false, "エントリー1曲 → 出演0曲"], ["ドラム2", false, "エントリー1曲 → 出演0曲"]]
      expect(input_names(row, "Vo")).to eq [["hidden", "schedule[members][#{target.id}][Vocal][mode]"], ["checkbox", "schedule[members][#{target.id}][Vocal][picks][]"]]
      expect(input_names(row, "Dr")).to eq [["hidden", "schedule[members][#{target.id}][Drums][mode]"], ["radio", "schedule[members][#{target.id}][Drums][first]"]]
      expect(row.css("[data-part] input").map { |input| input["form"] }.uniq).to eq ["time-schedule-form"]
      expect(row.css("[data-part='Vo'] .time-schedule__pick-rule, [data-part='Dr'] .time-schedule__pick-rule").map(&:text)).to eq %w[複数可 各回1人]
      expect(row.css(".time-schedule__pick-status").map(&:text)).to eq %w[要調整 要調整]
      # 候補が1人のパートは名前だけ。
      expect(row.at_css("[data-part='Ba']").text.squish).to eq "Ba ベース"
      expect(row.at_css("button[data-lineup-rounds='2']").text.strip).to eq "交代で2回演奏にする"
      expect(row.at_css("input[name='schedule[members][#{target.id}][_rounds]']")["value"]).to eq "1"
      plain = lineup_row(doc, "曲E")
      expect(plain.css(".time-schedule__pick, [data-lineup-rounds]")).to be_empty
    end

    it "選ぶ前のプレビューとExcelは要調整で、候補を採用済みとして載せない" do
      doc = page_doc(schedule: base_params)
      row = preview_rows(doc).find { |cells| cells[5].start_with?("曲D") }
      expect(row[9]).to eq "要調整（候補：ドラム1・ドラム2）"
      expect(doc.at_css(".time-schedule__members-lead").text).to include("「要調整」の曲が2件")
      get doc.at_css(".time-schedule__download-button")["href"]
      summary, rows = xlsx_rows(response.body)
      expect(rows.find { |cells| cells[5].to_s.start_with?("曲D") }.values_at(9, -1))
        .to eq ["要調整（候補：ドラム1・ドラム2）", "要調整：Vo・Drの担当者を「出演順・メンバー」で選んでください。"]
      expect(summary.to_h["演奏メンバー"]).to include("要調整2件")
    end

    it "ツインVo＋Dr交代は2枠。各回の行に1回目・2回目の担当を選ぶ欄を出し、プレビューとExcelが一致する" do
      doc = page_doc(schedule: base_params.merge(members: choices))
      preview = preview_rows(doc)
      sessions = preview.select { |cells| cells[4] == "セッション" }

      expect(sessions.map { |cells| [cells[5], cells[3], cells[9]] }).to include(["曲D（1回目）", "8", "ドラム1"], ["曲D（2回目）", "8", "ドラム2"])
      expect(sessions.select { |cells| cells[5].start_with?("曲D") }.map { |cells| cells[6] }).to eq ["ボーカル1\nボーカル2"] * 2
      expect(doc.css(".time-schedule__lineup").text).not_to include("担当：")
      first = lineup_row(doc, "曲D（1回目）")
      second = lineup_row(doc, "曲D（2回目）")
      expect(picks_of(first, "Dr").map { |name, checked, _| [name, checked] }).to eq [["ドラム1", true], ["ドラム2", false]]
      expect(picks_of(second, "Dr").map { |name, checked, _| [name, checked] }).to eq [["ドラム1", false], ["ドラム2", true]]
      expect(picks_of(second, "Vo").map { |name, checked, _| [name, checked] }).to eq [["ボーカル1", true], ["ボーカル2", true]]
      expect(input_names(second, "Dr")).to eq [["radio", "schedule[members][#{target.id}][Drums][second]"]]
      expect(input_names(second, "Vo")).to eq [["checkbox", "schedule[members][#{target.id}][Vocal][picks2][]"]]
      expect(first.at_css("input[name='schedule[members][#{target.id}][Drums][mode]']")["value"]).to eq "double"
      expect(first.at_css("input[name='schedule[members][#{target.id}][_rounds]']")["value"]).to eq "2"
      expect([first, second].map { |row| row.at_css("button[data-lineup-rounds='1']").text.strip }).to eq %w[1回演奏に戻す] * 2
      # 同じ人がほかの曲の候補にもいる場合も、今の選択での数字。
      expect(picks_of(first, "Dr").map(&:last)).to eq ["エントリー1曲 → 出演1曲（1回）"] * 2

      link = doc.at_css(".time-schedule__download-button")["href"]
      expect(Rack::Utils.parse_nested_query(URI(link).query).dig("schedule", "members", target.id.to_s, "Drums"))
        .to eq("mode" => "double", "first" => people["ドラム1"].id.to_s, "second" => people["ドラム2"].id.to_s)
      get link
      summary, rows = xlsx_rows(response.body)
      expect(excel_rows_for_lineup(rows)).to eq preview
      expect(summary).to eq doc.css(".time-schedule__summary-item").map { |item| [item.at_css("dt").text.strip, item.at_css("dd").text.strip] }
    end

    it "別の候補は該当のパートに理由を出し、他の曲の計算は続ける。2回演奏で両方の回に同じDrを選ぶと両方の回を担当する" do
      bad = { target.id.to_s => { "_rounds" => "2", "Drums" => { mode: "double", first: people["ドラム1"].id, second: people["ドラム1"].id },
                                  "Vocal" => { mode: "single", first: people["ドラム3"].id } } }
      doc = page_doc(schedule: base_params.merge(members: bad))

      row = lineup_row(doc, "曲D（1回目）")
      expect(row.css("[data-part='Vo'] .time-schedule__pick-problems li").map(&:text))
        .to eq ["選んだ人はVoの候補ではありません（「曲E」のDrの候補です）。Voの候補から選び直してください。"]
      expect(preview_rows(doc).select { |cells| cells[5].start_with?("曲D") }.map { |cells| cells[9] }).to eq %w[ドラム1 ドラム1]
      expect(preview_rows(doc).find { |cells| cells[5].start_with?("曲E") }[9]).to eq "ドラム3"
    end

    it "Baのツイン・同時複数採用を直接送っても受け付けない" do
      song("曲B", "Vocal" => ["ボーカル3"], "Drums" => ["ドラム3"], "Bass" => %w[ベース1 ベース2])
      bass_song = Song.find_by!(song_name: "曲B")
      doc = page_doc(schedule: base_params.merge(members: { bass_song.id.to_s => { "Bass" => { mode: "twin", first: people["ベース1"].id, second: people["ベース2"].id } } }))

      expect(preview_rows(doc).find { |cells| cells[5].start_with?("曲B") }[8]).to eq "要調整（候補：ベース1・ベース2）"
      expect(lineup_row(doc, "曲B").css("[data-part='Ba'] .time-schedule__pick-problems li").map(&:text))
        .to eq ["Baは同じ回に複数人を採用できません（Baは各回1人まで。同じ回に複数人を採用できるのはVo・Gtだけです）。"]
      together = page_doc(schedule: base_params.merge(members: { bass_song.id.to_s => { "Bass" => { mode: "together", picks: [people["ベース1"].id, people["ベース2"].id] } } }))
      expect(preview_rows(together).find { |cells| cells[5].start_with?("曲B") }[8]).to eq "要調整（候補：ベース1・ベース2）"
    end

    it "2回演奏の出演順を指定したまま1回に戻すと、不要な枠だけ外して再計算し、その旨を出す" do
      order = "s#{target.id}-2,s#{other.id},s#{target.id}-1"
      single = { target.id.to_s => choices[target.id.to_s].merge("_rounds" => "1") }
      doc = page_doc(schedule: base_params.merge(members: single, order: order))

      expect(doc.at_css(".time-schedule__order-notice").text).to include("演奏回数を変えた曲に合わせて出演順を直しました")
      expect(doc.css(".time-schedule__order-item").map { |item| item["data-token"] }).to eq ["s#{target.id}", "s#{other.id}"]
      expect(doc.at_css("#schedule_order")["value"]).to eq "s#{target.id},s#{other.id}"
      expect(preview_rows(doc).find { |cells| cells[5] == "曲D" }[9]).to eq "ドラム1"
      get doc.at_css(".time-schedule__download-button")["href"]
      expect(response).to have_http_status(:ok)
    end

    describe "一覧の描き直し(lineup)" do
      def lineup_doc_for(params)
        get lineup_public_event_time_schedule_path(event), params: { schedule: params }
        expect(response).to have_http_status(:ok)
        Nokogiri::HTML(response.body)
      end

      it "編集中の内容(2回演奏・出演順)で一覧だけを返し、時刻は同じ内容の再計算・Excelと一致する" do
        params = base_params.merge(members: choices.deep_merge(target.id.to_s => { "_rounds" => "2" }),
                                   order: "s#{target.id}-1,s#{other.id},s#{target.id}-2")
        partial = lineup_doc_for(params)
        expect(partial.at_css("section#time-schedule-order")).to be_present
        expect(partial.at_css(".time-schedule__form, .time-schedule__summary")).to be_nil
        expect(partial.css("[data-order-row='slot']").map { |li| li["data-token"] }).to eq ["s#{target.id}-1", "s#{other.id}", "s#{target.id}-2"]

        full = page_doc(schedule: params)
        expect(lineup_rows(partial)).to eq lineup_rows(full)
        get full.at_css(".time-schedule__download-button")["href"]
        _summary, rows = xlsx_rows(response.body)
        expect(excel_rows_for_lineup(rows)).to eq lineup_rows(partial)
      end

      it "1回演奏の曲を2回にすると、元の位置に1回目・2回目を続けて置き、Drは選ぶまで要調整のまま" do
        partial = lineup_doc_for(base_params.merge(order: "s#{other.id},s#{target.id}", members: { target.id.to_s => { "_rounds" => "2" } }))

        expect(partial.css("[data-order-row='slot']").map { |li| li["data-token"] }).to eq ["s#{other.id}", "s#{target.id}-1", "s#{target.id}-2"]
        expect(partial.css("li[data-song='#{target.id}']").map { |li| li["data-token"] }).to eq ["s#{target.id}-1", "s#{target.id}-2"]
        expect(picks_of(lineup_row(partial, "曲D（2回目）"), "Dr").map { |_, checked, _| checked }).to eq [false, false]
        expect(partial.at_css(".time-schedule__order-notice")).to be_nil
      end

      it "設定の値が正しくなければ理由を返す" do
        get lineup_public_event_time_schedule_path(event), params: { schedule: base_params.merge(end_time: "16:00") }
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.body).to include("終了時刻は開始時刻より後にしてください。")
      end
    end

    describe "Gt 2枠・候補2人の曲(1曲8分)" do
      let!(:guitar_song) do
        song("二本ギター曲", "Vocal" => ["ボーカル3"], "Guitar" => [["ギター1"], ["ギター2"]], "Drums" => ["ドラム3"])
      end

      def guitar_choice(mode, first = nil, second = nil)
        { guitar_song.id.to_s => { "Guitar" => { mode: mode, first: first && people[first].id, second: second && people[second].id } } }
      end

      # [内容, 分] のセッション行(二本ギター曲だけ)。Excel の同じ行と一致することも確かめる。
      def guitar_rows(members)
        doc = page_doc(schedule: base_params.merge(members: members))
        preview = preview_rows(doc)
        get doc.at_css(".time-schedule__download-button")["href"]
        _summary, rows = xlsx_rows(response.body)
        expect(excel_rows_for_lineup(rows)).to eq preview
        [doc, preview.select { |cells| cells[5].start_with?("二本ギター曲") }.map { |cells| [cells[5], cells[3], cells[6], cells[7], cells[9]] }]
      end

      it "① 初期状態は2人ともチェック済み(従来どおり同じ回に出演)で1回(8分)" do
        doc, rows = guitar_rows({})

        expect(rows).to eq [["二本ギター曲", "8", "ボーカル3", "ギター1\nギター2", "ドラム3"]]
        expect(picks_of(lineup_row(doc, "二本ギター曲"), "Gt").map { |name, checked, _| [name, checked] }).to eq [["ギター1", true], ["ギター2", true]]
        expect(lineup_row(doc, "二本ギター曲").at_css("[data-part='Gt'] .time-schedule__pick-status")).to be_nil
      end

      it "② 1人に絞ると選んだ人だけで1回(8分)" do
        doc, rows = guitar_rows(guitar_choice("single", "ギター2"))

        expect(rows).to eq [["二本ギター曲", "8", "ボーカル3", "ギター2", "ドラム3"]]
        expect(picks_of(lineup_row(doc, "二本ギター曲"), "Gt").map { |_, checked, _| checked }).to eq [false, true]
      end

      it "③ 交代・2回演奏(#297 の指定)は各回1人ずつ(8分×2＝16分)。各回の行でその回の担当にチェック" do
        doc, rows = guitar_rows(guitar_choice("double", "ギター1", "ギター2"))

        expect(rows).to eq [
          ["二本ギター曲（1回目）", "8", "ボーカル3", "ギター1", "ドラム3"],
          ["二本ギター曲（2回目）", "8", "ボーカル3", "ギター2", "ドラム3"]
        ]
        expect(picks_of(lineup_row(doc, "二本ギター曲（1回目）"), "Gt").map { |_, checked, _| checked }).to eq [true, false]
        expect(picks_of(lineup_row(doc, "二本ギター曲（2回目）"), "Gt").map { |_, checked, _| checked }).to eq [false, true]
      end
    end

    describe "Vo候補4人の曲(1曲8分)" do
      let(:long_title) { "とても長い曲名のバラード〜夜明けの向こうで君を待つ〜（アコースティック・バージョン）" }
      let!(:vocal_song) do
        song(long_title, "Vocal" => %w[ボーカル1 ボーカル2 ボーカル3 ボーカル4], "Bass" => ["ベース"], "Drums" => %w[ドラム1 ドラム2])
      end

      def vocal_choice(names, drums: { mode: "single", first: people["ドラム1"].id })
        { vocal_song.id.to_s => { "Vocal" => { mode: "together", picks: names.map { |name| people[name].id } }, "Drums" => drums } }
      end

      def vocal_rows(members)
        doc = page_doc(schedule: base_params.merge(members: members))
        preview = preview_rows(doc)
        get doc.at_css(".time-schedule__download-button")["href"]
        _summary, rows = xlsx_rows(response.body)
        expect(excel_rows_for_lineup(rows)).to eq preview
        [doc, preview.select { |cells| cells[5].start_with?(long_title) }.map { |cells| [cells[6], cells[9], cells[3]] }]
      end

      it "3人→4人→1人と選び直しても1枠8分で、選んだ人だけがプレビュー・Excelに載る" do
        [%w[ボーカル1 ボーカル2 ボーカル4], %w[ボーカル1 ボーカル2 ボーカル3 ボーカル4], %w[ボーカル3]].each do |names|
          doc, rows = vocal_rows(vocal_choice(names))

          expect(rows).to eq [[names.join("\n"), "ドラム1", "8"]]
          checked = picks_of(lineup_row(doc, long_title), "Vo").select { |_, value, _| value }.map(&:first)
          expect(checked).to eq names
        end
      end

      it "Vo3人＋Dr交代は計16分。候補名の横の出演状況は、ほかの曲の候補にいる同じ人も今の選択で数える" do
        choices = vocal_choice(%w[ボーカル1 ボーカル2 ボーカル3], drums: { mode: "double", first: people["ドラム1"].id, second: people["ドラム2"].id })
        doc, rows = vocal_rows(choices)

        expect(rows.map(&:last)).to eq %w[8 8]
        counts = picks_of(lineup_row(doc, "#{long_title}（1回目）"), "Vo").to_h { |name, _, text| [name, text] }
        expect(counts).to eq("ボーカル1" => "エントリー2曲 → 出演1曲（2回）", "ボーカル2" => "エントリー2曲 → 出演1曲（2回）",
                             "ボーカル3" => "エントリー2曲 → 出演2曲（3回）", "ボーカル4" => "エントリー1曲 → 出演0曲")
        # 曲D(要調整)の行の候補にも同じ人の同じ数字。
        expect(picks_of(lineup_row(doc, "曲D"), "Vo").to_h { |name, _, text| [name, text] })
          .to eq("ボーカル1" => "エントリー2曲 → 出演1曲（2回）", "ボーカル2" => "エントリー2曲 → 出演1曲（2回）")
        expect(picks_of(lineup_row(doc, "#{long_title}（2回目）"), "Dr").to_h { |name, _, text| [name, text] })
          .to eq("ドラム1" => "エントリー2曲 → 出演1曲（1回）", "ドラム2" => "エントリー2曲 → 出演1曲（1回）")
        expect(Song.find(vocal_song.id).join_parts.flat_map(&:join_part_customers).size).to eq 7
      end
    end
  end
end
