require "rails_helper"
require "zip"

RSpec.describe "タイムスケジュールの出演順の編集", type: :request do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:member) { FactoryBot.create(:customer, name: "一般メンバー") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "出演順ライブ",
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
  let!(:band_a) { band("バンドA", drum: "ドラムA", songs: %w[A曲1 A曲2]) }
  let!(:band_b) { band("バンドB", drum: "ドラムB", songs: %w[B曲1]) }
  let!(:song1) { session_song("曲1") }
  let!(:song2) { session_song("曲2") }
  # 休憩0回・転換10分。ほかは既定値(バンド30分・セッション8分・準備15分・片付け15分)。
  let(:base_params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "30", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "0", cleanup_minutes: "15" }
  end
  let(:grouped) { "b#{band_a.id},b#{band_b.id},s#{song1.id},s#{song2.id}" }
  let(:mixed) { "b#{band_a.id},s#{song1.id},b#{band_b.id},s#{song2.id}" }

  def session_song(name)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    { "Vocal" => "ボーカル", "Drums" => "ドラムC", "Bass" => "ベース" }.each do |part, person|
      JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
    end
    song
  end

  def band(name, drum:, songs:)
    created = songs.map { |title| FactoryBot.create(:song, event: event, song_name: title, position: position[0] += 1) }
    event.event_bands.create!(name: name, selected_song_ids: created.map(&:id)).tap do |record|
      record.members.create!(part_name: "Drums", customer: people[drum])
    end
  end

  before do
    event.community.update!(owner_id: owner.id)
  end

  def page_doc(params)
    get public_event_time_schedule_path(event), params: params
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def summary_of(doc)
    doc.css(".time-schedule__summary-item").to_h { |item| [item.at_css("dt").text.strip, item.at_css("dd").text.strip] }
  end

  def preview_rows(doc)
    doc.css(".time-schedule__table tbody tr").map do |tr|
      tr.css("td").map { |td| td.children.map { |node| node.name == "br" ? "\n" : (node["data-cell-members"] ? "" : node.text) }.join.strip }
    end
  end

  def outline(doc)
    preview_rows(doc).map { |cells| [cells[4], cells[5].lines.first.chomp] }
  end

  def editor_titles(doc)
    doc.css(".time-schedule__order-item .time-schedule__order-title").map(&:text)
  end

  def query_of(link)
    Rack::Utils.parse_nested_query(URI(link["href"]).query)
  end

  def xlsx_rows(binary)
    Zip::File.open_buffer(StringIO.new(binary)) do |zip|
      shared = Nokogiri::XML(zip.read("xl/sharedStrings.xml")).remove_namespaces!.css("si").map { |si| si.css("t").map(&:text).join }
      rows = Nokogiri::XML(zip.read("xl/worksheets/sheet1.xml")).remove_namespaces!.css("sheetData row").map do |row|
        row.css("c").map { |cell| (value = cell.at_css("v")&.text) && cell["t"] == "s" ? shared[value.to_i] : value.to_s }
      end
      header = rows.index { |row| row.first(2) == %w[No. 開始] }
      return [rows[2...header].map { |row| row.values_at(0, 3) }.reject { |row| row.all?(&:blank?) }, rows[(header + 1)..]]
    end
  end

  def download_matches_preview(doc)
    get doc.at_css(".time-schedule__download-button")["href"]
    expect(response).to have_http_status(:ok)
    summary, rows = xlsx_rows(response.body)
    expect(rows).to eq preview_rows(doc)
    expect(summary.first(summary_of(doc).size)).to eq summary_of(doc).to_a
  end

  context "主催者" do
    before { sign_in owner }

    it "初期表示はおまかせ順で、「出演順を編集」にバンドとセッション曲が同じ一覧で並ぶ" do
      doc = page_doc(schedule: base_params)
      editor = doc.at_css("details#time-schedule-order")
      expect(editor.at_css(".time-schedule__order-summary-label").text).to eq "出演順を編集"
      expect(editor.at_css(".time-schedule__order-mode").text).to eq "おまかせ順（ドラム → ベース → 元の曲順）"
      expect(editor.attribute("open")).to be_nil
      expect(editor_titles(doc)).to match_array ["🎸 バンドA", "🎸 バンドB", "曲1", "曲2"]
      expect(editor.css(".time-schedule__order-item").map { |item| item["data-token"] }.join(","))
        .to eq editor.at_css(".time-schedule__order-apply")["value"]
      first = editor.at_css(".time-schedule__order-item")
      expect(first.css("button").map(&:text).map(&:strip)).to eq %w[上へ 下へ]
      expect(first.at_css("button[data-order-move=up]")["disabled"]).to be_present
      expect(first.css("select option").map(&:text)).to eq %w[1番目へ 2番目へ 3番目へ 4番目へ]
      expect(editor.at_css(".time-schedule__order-reset").text.strip).to eq "出演順をおまかせに戻す"
      expect(doc.at_css("#schedule_order")).to be_nil
      expect(summary_of(doc)).not_to have_key("出演順")
    end

    it "「この順番で再計算」で混在順を反映し、転換が1回増えて終了予定が10分遅くなる。プレビューとExcelが一致する" do
      doc = page_doc(schedule: base_params, order_edit: grouped)
      expect(summary_of(doc).values_at("終了予定", "出演順")).to eq ["19:06", "主催者が指定した順番"]
      expect(outline(doc).count { |kind, _| kind == "転換" }).to eq 2

      doc = page_doc(schedule: base_params.merge(order: grouped), order_edit: mixed)
      expect(doc.at_css(".time-schedule__order-notice").text).to eq "指定した出演順で再計算しました。"
      expect(doc.at_css("details#time-schedule-order").attribute("open")).not_to be_nil
      expect(editor_titles(doc)).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
      expect(doc.at_css("#schedule_order")["value"]).to eq mixed
      expect(outline(doc)).to eq [
        %w[準備 準備・リハーサル], ["バンド", "🎸 バンドA"], %w[転換 転換（バンドA\ →\ セッション）], %w[セッション 曲1],
        %w[転換 転換（セッション\ →\ バンドB）], ["バンド", "🎸 バンドB"], %w[転換 転換（バンドB\ →\ セッション）], %w[セッション 曲2], %w[片付け 片付け]
      ]
      expect(summary_of(doc).values_at("終了予定", "余り／超過")).to eq ["19:16", "余り164分"]
      expect(summary_of(doc)["内訳"]).to include("転換3回×10分")
      expect(query_of(doc.at_css(".time-schedule__download-button"))["schedule"]).to include("order" => mixed)
      download_matches_preview(doc)

      # 持ち時間を変えて再計算しても同じ手動順を引き継ぐ。
      doc = page_doc(schedule: base_params.merge(order: mixed, band_minutes: "40"))
      expect(editor_titles(doc)).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
      expect(summary_of(doc)["終了予定"]).to eq "19:36"

      # 「出演順をおまかせに戻す」
      doc = page_doc(schedule: base_params.merge(order: mixed), order_reset: "1")
      expect(doc.at_css(".time-schedule__order-notice").text).to include("おまかせ順（ドラム → ベース → 元の曲順）に戻して再計算しました。")
      expect(doc.at_css("#schedule_order")).to be_nil
      expect(doc.at_css(".time-schedule__order-mode").text).to start_with("おまかせ順")
      expect(summary_of(doc)).not_to have_key("出演順")
      expect(query_of(doc.at_css(".time-schedule__download-button"))["schedule"]).not_to have_key("order")
    end

    it "混在順のまま時間の調整案を適用・取消でき、案は実際の転換回数で計算される。Excelも同じ順番" do
      params = base_params.merge(end_time: "19:00", order: mixed)
      shown = page_doc(schedule: params, adjust: "show")
      expect(shown.at_css(".time-schedule__plans-title").text.strip).to eq "時間の調整案（16分超過）"
      expect(shown.css(".time-schedule__plan-changes li").map(&:text)).to include(a_string_starting_with("転換：1回10分 → 5分（3回、計15分短縮）"))
      card = shown.css(".time-schedule__plan").find { |plan| plan.text.include?("転換：1回10分") }
      displayed = card.css(".time-schedule__plan-result-item").to_h { |item| [item.at_css("dt").text, item.at_css("dd").text] }

      doc = page_doc(schedule: params, apply_plan: card["data-plan"], adjust_base: shown.at_css("#adjust_base")["value"])
      expect(doc.at_css(".time-schedule__adjust-applied")).to be_present
      expect(summary_of(doc).values_at("終了予定", "余り／超過")).to eq displayed.values_at("変更後の終了予定", "残る余り／超過")
      expect(editor_titles(doc)).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
      expect(outline(doc).count { |kind, _| kind == "転換" }).to eq 3
      expect(doc.at_css("#schedule_order")["value"]).to eq mixed
      download_matches_preview(doc)

      revert = doc.at_css(".time-schedule__revert")
      expect(query_of(revert)["schedule"]).to include("order" => mixed, "changeover_minutes" => "10")
      doc = page_doc(query_of(revert))
      expect(editor_titles(doc)).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
      expect(summary_of(doc)["余り／超過"]).to eq "16分超過"
    end

    it "編集中に出演枠が増減した・重複や別イベントの枠がある指定は、進行表もExcelも作らず、確認し直せる表示にする" do
      new_band = event.event_bands.create!(name: "後から追加バンド")
      doc = page_doc(schedule: base_params, order_edit: mixed)
      problems = doc.at_css(".time-schedule__order-problems")
      expect(problems.text).to include("指定した出演順が今のイベントの出演枠と一致しないため、進行表とExcelは作成していません。",
                                       "指定した出演順に入っていない出演枠があります：🎸 後から追加バンド")
      expect(doc.at_css(".time-schedule__table, .time-schedule__download-button")).to be_nil

      expect(query_of(doc.at_css(".time-schedule__order-auto"))["schedule"]).not_to have_key("order")
      reconcile = doc.at_css(".time-schedule__order-reconcile")
      expect(query_of(reconcile)["schedule"]["order"]).to eq "#{mixed},b#{new_band.id}"
      doc = page_doc(query_of(reconcile))
      expect(doc.at_css(".time-schedule__order-notice").text).to include("増えた枠は最後に置いています")
      expect(editor_titles(doc)).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2", "🎸 後から追加バンド"]

      other_event = FactoryBot.create(:event, :event_with_songs, community: event.community)
      get download_public_event_time_schedule_path(event),
          params: { schedule: base_params.merge(order: "#{mixed},b#{new_band.id},s#{other_event.songs.first.id},s#{song1.id}") }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.media_type).to eq "text/html"
      doc = Nokogiri::HTML(response.body)
      expect(doc.css(".time-schedule__order-problems li").map(&:text)).to eq [
        "同じ出演枠が2回以上指定されています：曲1",
        "今のイベントの出演枠ではない項目が1件あります（削除された・成立しなくなった・別のイベントの枠など）。"
      ]
    end

    it "出演順を指定してもイベントの曲順・開始時刻は変わらない" do
      before_state = [event.songs.order(:id).pluck(:id, :position), event.reload.event_start_time]
      page_doc(schedule: base_params, order_edit: mixed)
      get download_public_event_time_schedule_path(event), params: { schedule: base_params.merge(order: mixed) }
      expect(response).to have_http_status(:ok)
      expect([event.songs.order(:id).pluck(:id, :position), event.reload.event_start_time]).to eq before_state
    end
  end

  it "出演順を指定しても、権限の無い会員は画面もExcelも使えない" do
    sign_in member
    get public_event_time_schedule_path(event), params: { schedule: base_params, order_edit: mixed }
    expect(response).to redirect_to(public_event_path(event))
    get download_public_event_time_schedule_path(event), params: { schedule: base_params.merge(order: mixed) }
    expect(response).to redirect_to(public_event_path(event))
  end
end
