require "rails_helper"
require "zip"

RSpec.describe "タイムスケジュールの演奏メンバーを調整", type: :request do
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
    doc.css(".time-schedule__table tbody tr").map do |tr|
      tr.css("td").map { |td| td.children.map { |node| node.name == "br" ? "\n" : (node["data-cell-members"] ? "" : node.text) }.join.strip }
    end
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

  it "権限の無い会員は、採用結果を付けても画面もExcelも使えない" do
    sign_in member
    get public_event_time_schedule_path(event), params: { schedule: base_params.merge(members: choices) }
    expect(response).to redirect_to(public_event_path(event))
    get download_public_event_time_schedule_path(event), params: { schedule: base_params.merge(members: choices) }
    expect(response).to redirect_to(public_event_path(event))
  end

  context "主催者" do
    before { sign_in owner }

    it "設定前の画面にも調整欄を出し、要調整の曲・パートと候補を名前で選べる。Ba・Drにツインの選択肢は無い" do
      doc = page_doc({})
      song_item = doc.at_css("#time-schedule-member-song-#{target.id}")

      expect(doc.at_css("#time-schedule-members").key?("open")).to be true
      expect(doc.at_css(".time-schedule__members-chip--pending").text).to eq "要調整2件"
      expect(song_item.css(".time-schedule__member-part-legend").map { |node| node.text.squish })
        .to eq ["Vo 候補2人：ボーカル1・ボーカル2", "Dr 候補2人：ドラム1・ドラム2"]
      modes = ->(key) { song_item.css("select[name='schedule[members][#{target.id}][#{key}][mode]'] option").map(&:text) }
      expect(modes.call("Vocal")).to eq ["選んでください", "同じ回に出演（人数をチェックで選ぶ）", "交代・2回演奏（各回1人ずつ）"]
      expect(modes.call("Drums")).to eq ["選んでください", "1人に絞る・1回演奏", "交代・2回演奏（各回1人ずつ）"]
      expect(song_item.css("select[name='schedule[members][#{target.id}][Drums][first]'] option").map(&:text))
        .to eq ["選んでください", "ドラム1：エントリー1曲 → 出演0曲", "ドラム2：エントリー1曲 → 出演0曲"]
      expect(song_item.css("input[name='schedule[members][#{target.id}][Drums][picks][]']")).to be_empty
      expect(doc.at_css("#time-schedule-member-song-#{other.id}")).to be_nil
    end

    it "選ぶ前のプレビューとExcelは要調整で、候補を採用済みとして載せない" do
      doc = page_doc(schedule: base_params)
      row = preview_rows(doc).find { |cells| cells[5].start_with?("曲D") }

      expect(row[9]).to eq "要調整（候補：ドラム1・ドラム2）"
      expect(doc.at_css(".time-schedule__members-lead").text).to include("「要調整」の曲が2件")
      get doc.at_css(".time-schedule__download-button")["href"]
      summary, rows = xlsx_rows(response.body)
      expect(rows.find { |cells| cells[5].to_s.start_with?("曲D") }.values_at(9, -1))
        .to eq ["要調整（候補：ドラム1・ドラム2）", "要調整：Vo・Drの担当者を「演奏メンバーを調整」で選んでください。"]
      expect(summary.to_h["演奏メンバー"]).to include("要調整2件")
    end

    it "ツインVo＋Dr交代は2枠。選択を画面に残し、回ごとの組み合わせを示し、プレビューとExcelが一致する" do
      doc = page_doc(schedule: base_params.merge(members: choices))
      preview = preview_rows(doc)
      sessions = preview.select { |cells| cells[4] == "セッション" }

      expect(sessions.map { |cells| [cells[5], cells[3], cells[9]] }).to include(
        ["曲D（1回目）\n担当：Vo ボーカル1・ボーカル2（ツイン）／Ba ベース／Dr ドラム1", "8", "ドラム1"],
        ["曲D（2回目）\n担当：Vo ボーカル1・ボーカル2（ツイン）／Ba ベース／Dr ドラム2", "8", "ドラム2"]
      )
      expect(doc.at_css("select[name='schedule[members][#{target.id}][Drums][mode]'] option[selected]")["value"]).to eq "double"
      expect(doc.css("#time-schedule-member-song-#{target.id} .time-schedule__member-rounds li").map(&:text))
        .to eq ["1回目：Vo ボーカル1・ボーカル2・Dr ドラム1", "2回目：Vo ボーカル1・ボーカル2・Dr ドラム2"]
      expect(doc.css(".time-schedule__order-item .time-schedule__order-title").map(&:text))
        .to include("曲D（1回目）", "曲D（2回目）")

      link = doc.at_css(".time-schedule__download-button")["href"]
      expect(Rack::Utils.parse_nested_query(URI(link).query).dig("schedule", "members", target.id.to_s, "Drums"))
        .to eq("mode" => "double", "first" => people["ドラム1"].id.to_s, "second" => people["ドラム2"].id.to_s)
      get link
      summary, rows = xlsx_rows(response.body)
      expect(rows).to eq preview
      expect(summary).to eq doc.css(".time-schedule__summary-item").map { |item| [item.at_css("dt").text.strip, item.at_css("dd").text.strip] }
    end

    it "別の候補・二重指定は該当の曲・パートに理由を出し、他の曲の計算は続ける" do
      bad = { target.id.to_s => { "Drums" => { mode: "double", first: people["ドラム1"].id, second: people["ドラム1"].id },
                                  "Vocal" => { mode: "single", first: people["ドラム3"].id } } }
      doc = page_doc(schedule: base_params.merge(members: bad))

      problems = doc.css("#time-schedule-member-song-#{target.id} .time-schedule__member-problems li").map(&:text)
      expect(problems).to eq [
        "Vo：選んだ人はVoの候補ではありません（「曲E」のDrの候補です）。Voの候補から選び直してください。",
        "Dr：Drに同じ人を2回指定しています。別の人を選んでください。"
      ]
      expect(preview_rows(doc).find { |cells| cells[5].start_with?("曲E") }[9]).to eq "ドラム3"
    end

    it "Baのツイン・同時複数採用を直接送っても受け付けない" do
      song("曲B", "Vocal" => ["ボーカル3"], "Drums" => ["ドラム3"], "Bass" => %w[ベース1 ベース2])
      bass_song = Song.find_by!(song_name: "曲B")
      doc = page_doc(schedule: base_params.merge(members: { bass_song.id.to_s => { "Bass" => { mode: "twin", first: people["ベース1"].id, second: people["ベース2"].id } } }))

      expect(preview_rows(doc).find { |cells| cells[5].start_with?("曲B") }[8]).to eq "要調整（候補：ベース1・ベース2）"
      expect(doc.css("#time-schedule-member-song-#{bass_song.id} .time-schedule__member-problems li").map(&:text))
        .to eq ["Ba：Baは同じ回に複数人を採用できません（Baは各回1人まで。同じ回に複数人を採用できるのはVo・Gtだけです）。"]
      together = page_doc(schedule: base_params.merge(members: { bass_song.id.to_s => { "Bass" => { mode: "together", picks: [people["ベース1"].id, people["ベース2"].id] } } }))
      expect(preview_rows(together).find { |cells| cells[5].start_with?("曲B") }[8]).to eq "要調整（候補：ベース1・ベース2）"
    end

    it "2回演奏の出演順を指定したまま1回に戻すと、不要な枠だけ外して再計算し、その旨を出す" do
      order = "s#{target.id}-2,s#{other.id},s#{target.id}-1"
      single = { target.id.to_s => choices[target.id.to_s].merge("Drums" => { mode: "single", first: people["ドラム2"].id }) }
      doc = page_doc(schedule: base_params.merge(members: single, order: order))

      expect(doc.at_css(".time-schedule__order-notice").text).to include("演奏回数を変えた曲に合わせて出演順を直しました")
      expect(doc.css(".time-schedule__order-item").map { |item| item["data-token"] }).to eq ["s#{target.id}", "s#{other.id}"]
      expect(doc.at_css("#schedule_order")["value"]).to eq "s#{target.id},s#{other.id}"
      get doc.at_css(".time-schedule__download-button")["href"]
      expect(response).to have_http_status(:ok)
    end

    describe "Gt 2枠・候補2人の曲(1曲8分)" do
      let!(:guitar_song) do
        song("二本ギター曲", "Vocal" => ["ボーカル3"], "Guitar" => [["ギター1"], ["ギター2"]], "Drums" => ["ドラム3"])
      end

      # hidden の欄(採用方法で使わない欄)を除いた見出し。
      def visible_labels(part)
        part.css(".time-schedule__label").reject { |node| node.ancestors.any? { |ancestor| ancestor["hidden"] } }.map { |node| node.text.strip }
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
        expect(rows).to eq preview
        [doc, preview.select { |cells| cells[5].start_with?("二本ギター曲") }.map { |cells| [cells[5], cells[3]] }]
      end

      it "① 初期状態は調整欄に出し、ツイン・1回演奏が選ばれた状態で2人とも1回(8分)" do
        doc, rows = guitar_rows({})
        part = doc.at_css("#time-schedule-member-song-#{guitar_song.id} fieldset[data-member-part='Guitar']")

        expect(rows).to eq [["二本ギター曲\n担当：Vo ボーカル3／Gt ギター1・ギター2（ツイン）／Dr ドラム3", "8"]]
        expect(part.at_css("select[name$='[mode]'] option[selected]")["value"]).to eq "together"
        expect(part.css("input[name$='[picks][]'][checked]").map { |box| box["value"].to_i }).to eq [people["ギター1"].id, people["ギター2"].id]
        expect(visible_labels(part)).to eq ["採用方法", "同じ回に出演する人（何人でも選べます）"]
        expect(part.at_css("[data-member-together]").text.strip).to eq "2人で1回演奏（ツイン）"
        expect(doc.at_css("#time-schedule-member-song-#{guitar_song.id} .time-schedule__members-chip").text).to eq "従来どおり"
      end

      it "② 1人に絞ると選んだ人だけで1回(8分)" do
        _doc, rows = guitar_rows(guitar_choice("single", "ギター2"))

        expect(rows).to eq [["二本ギター曲\n担当：Vo ボーカル3／Gt ギター2／Dr ドラム3", "8"]]
      end

      it "③ 交代・2回演奏は各回1人ずつ(8分×2＝16分)。見出しは1回目／2回目" do
        doc, rows = guitar_rows(guitar_choice("double", "ギター1", "ギター2"))
        part = doc.at_css("#time-schedule-member-song-#{guitar_song.id} fieldset[data-member-part='Guitar']")

        expect(rows).to eq [
          ["二本ギター曲（1回目）\n担当：Vo ボーカル3／Gt ギター1／Dr ドラム3", "8"],
          ["二本ギター曲（2回目）\n担当：Vo ボーカル3／Gt ギター2／Dr ドラム3", "8"]
        ]
        expect(rows.sum { |row| row[1].to_i }).to eq 16
        expect(visible_labels(part)).to eq %w[採用方法 1回目 2回目]
      end
    end

    describe "Vo候補4人の曲と、曲別・人別の一覧(1曲8分)" do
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
        expect(rows).to eq preview
        [doc, preview.select { |cells| cells[5].start_with?(long_title) }.map { |cells| [cells[5].lines.last.strip, cells[3]] }]
      end

      def people_counts(doc)
        doc.css(".time-schedule__overview-person-summary").to_h do |summary|
          [summary.at_css(".time-schedule__overview-person-name").text, summary.at_css(".time-schedule__overview-person-counts").text]
        end
      end

      it "3人→4人→1人と選び直しても1枠8分で、選んだ人だけがプレビュー・Excelに載る" do
        [[%w[ボーカル1 ボーカル2 ボーカル4], "担当：Vo ボーカル1・ボーカル2・ボーカル4（3人）／Ba ベース／Dr ドラム1", "3人で1回演奏"],
         [%w[ボーカル1 ボーカル2 ボーカル3 ボーカル4], "担当：Vo ボーカル1・ボーカル2・ボーカル3・ボーカル4（4人）／Ba ベース／Dr ドラム1", "4人で1回演奏"],
         [%w[ボーカル3], "担当：Vo ボーカル3／Ba ベース／Dr ドラム1", "1人で演奏"]].each do |names, line, label|
          doc, rows = vocal_rows(vocal_choice(names))

          expect(rows).to eq [[line, "8"]]
          part = doc.at_css("#time-schedule-member-song-#{vocal_song.id} fieldset[data-member-part='Vocal']")
          expect(part.css("input[name$='[picks][]'][checked]").map { |box| box["value"].to_i }).to eq names.map { |name| people[name].id }
          expect(part.at_css("[data-member-together]").text.strip).to eq label
        end
      end

      it "Vo3人＋Dr交代は計16分。一覧で曲別に両方の回のVo3人・各回のDrを示し、人別にVo各1曲（2回）・Dr各1曲（1回）と数える" do
        choices = vocal_choice(%w[ボーカル1 ボーカル2 ボーカル3], drums: { mode: "double", first: people["ドラム1"].id, second: people["ドラム2"].id })
        doc, rows = vocal_rows(choices)

        expect(rows.map(&:last)).to eq %w[8 8]
        songs = doc.css(".time-schedule__overview-song").map do |item|
          [item.at_css(".time-schedule__overview-song-title").text,
           item.css(".time-schedule__overview-part").map { |part| part.css("span").map(&:text).join(" ") }]
        end
        # 調整が要らない曲(曲E)も載せ、要調整の曲(曲D)は区別する。
        expect(songs).to include(
          ["#{long_title}（1回目）", ["Vo ボーカル1・ボーカル2・ボーカル3", "Ba ベース", "Dr ドラム1"]],
          ["#{long_title}（2回目）", ["Vo ボーカル1・ボーカル2・ボーカル3", "Ba ベース", "Dr ドラム2"]],
          ["曲E", ["Vo ボーカル3", "Ba ベース", "Dr ドラム3"]]
        )
        expect(doc.css(".time-schedule__overview-song--pending .time-schedule__overview-song-title").map(&:text)).to eq ["曲D"]
        expect(people_counts(doc)).to include(
          "ボーカル1" => "エントリー2曲 → 出演1曲（2回）", "ボーカル2" => "エントリー2曲 → 出演1曲（2回）",
          "ボーカル3" => "エントリー2曲 → 出演2曲（3回）", "ボーカル4" => "エントリー1曲 → 出演0曲",
          "ドラム1" => "エントリー2曲 → 出演1曲（1回）", "ドラム2" => "エントリー2曲 → 出演1曲（1回）"
        )
        items = doc.at_css(".time-schedule__overview-person[data-person='#{people['ボーカル1'].id}']").css("li").map { |node| node.text.strip }
        expect(items).to eq ["曲D［Vo］：採用なし（要調整あり）", "#{long_title}［Vo］：採用：1回目 Vo／2回目 Vo"]
        expect(doc.at_css(".time-schedule__overview-scope").text).to include("今の進行表に載るセッション曲の演奏回")
        # 候補の欄にも件数。
        part = doc.at_css("#time-schedule-member-song-#{vocal_song.id} fieldset[data-member-part='Vocal']")
        expect(part.css("[data-member-counts]").map { |node| node.text.strip })
          .to eq ["エントリー2曲 → 出演1曲（2回）", "エントリー2曲 → 出演1曲（2回）", "エントリー2曲 → 出演2曲（3回）", "エントリー1曲 → 出演0曲"]
        data = JSON.parse(doc.at_css("[data-overview-data]").text)
        expect(data["songs"].map { |song| song["id"] }).to include(vocal_song.id, other.id)
        expect(Song.find(vocal_song.id).join_parts.flat_map(&:join_part_customers).size).to eq 7
      end
    end
  end
end
