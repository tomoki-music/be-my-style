require "rails_helper"
require "zip"

RSpec.describe "タイムスケジュールの時間の調整案", type: :request do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "調整案ライブ",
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
  let(:solo) { event.event_bands.find_by!(name: "個別30分バンド") }
  # 17:00〜22:00、共通バンド4組×40分＋個別1組×30分、セッション12曲×8分、準備30分、転換5回×10分、休憩1回×10分、片付け30分。
  let(:base_params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "40", session_song_minutes: "8", prep_minutes: "30",
      changeover_minutes: "10", break_minutes: "10", break_count: "1", cleanup_minutes: "30",
      band_overrides: { solo.id.to_s => "30" } }
  end

  before do
    event.community.update!(owner_id: owner.id)
    12.times do |index|
      song = FactoryBot.create(:song, event: event, song_name: "セッション#{index + 1}", position: index + 1)
      { "Vocal" => "ボーカル", "Drums" => index.even? ? "ドラムA" : "ドラムB", "Bass" => "ベース" }.each do |part, person|
        JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
      end
    end
    %w[バンド1 バンド2 バンド3 バンド4 個別30分バンド].each { |name| event.event_bands.create!(name: name) }
    sign_in owner
  end

  def page_doc(params)
    get public_event_time_schedule_path(event), params: params
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def selected(doc, id)
    doc.at_css("##{id} option[selected]")&.text || doc.at_css("##{id}")["value"]
  end

  def summary_of(doc)
    doc.css(".time-schedule__summary-item").to_h { |item| [item.at_css("dt").text.strip, item.at_css("dd").text.strip] }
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
      return [rows[2...header].map { |row| row.values_at(0, 3) }.reject { |row| row.all?(&:blank?) }, rows[(header + 1)..]]
    end
  end

  # 画面の「この案で再計算」と同じ送信(フォームの今の値 + 押した案 + 案を作った時点の設定の要約)。
  def apply_params(doc, plan, schedule: base_params)
    { schedule: schedule, apply_plan: plan, adjust_base: doc.at_css("#adjust_base")["value"] }
  end

  it "プレビューでは「時間の調整案を見る」だけを出し、押すと設定を変えずに最大3件の案を表示する" do
    doc = page_doc(schedule: base_params)
    expect(summary_of(doc)["余り／超過"]).to eq "106分超過"
    button = doc.at_css(".time-schedule__adjust-button")
    expect(button.text.strip).to eq "時間の調整案を見る"
    expect(button.attributes.transform_values(&:value)).to include("form" => "time-schedule-form", "name" => "adjust", "value" => "show")
    expect(doc.css(".time-schedule__plan")).to be_empty

    doc = page_doc(schedule: base_params, adjust: "show")
    expect(doc.at_css(".time-schedule__plans-title").text.strip).to eq "時間の調整案（106分超過）"
    plans = doc.css(".time-schedule__plan")
    expect(plans.map { |plan| plan.at_css(".time-schedule__plan-title").text }).to eq %w[運営時間を保つ案 複数項目を組み合わせる案 演奏時間を保つ案]
    combined = plans[1]
    expect(combined.css(".time-schedule__plan-changes li").map(&:text)).to include(
      "共通のバンド枠：1組40分 → 30分（「共通の時間」の4組、計40分短縮）",
      "転換：1回10分 → 5分（5回、計25分短縮）。当日の機材入れ替えに使えるのは1回5分です"
    )
    expect(combined.text).to include("持ち時間を個別に指定した1組は変えません。")
    expect(combined.css(".time-schedule__plan-result-item").map { |item| item.css("dt, dd").map(&:text) })
      .to eq [["現在から", "107分短縮"], ["変更後の終了予定", "21:59"], ["残る余り／超過", "余り1分"]]
    expect(plans[2].at_css(".time-schedule__plan-shortfall").text).to eq "それでもあと46分の調整が必要です。"
    expect(plans[2].at_css(".time-schedule__plan-chip").text).to eq "あと46分"

    # 案を見ただけでは設定・プレビュー・Excelのリンクは変わらない。
    expect([selected(doc, "schedule_band_minutes"), selected(doc, "schedule_changeover_minutes")]).to eq %w[40分 10]
    expect(summary_of(doc)["終了予定"]).to eq "23:46"
    expect(Rack::Utils.parse_nested_query(URI(doc.at_css(".time-schedule__download-button")["href"]).query)["schedule"])
      .to include("band_minutes" => "40", "changeover_minutes" => "10")
  end

  it "「この案で再計算」でフォーム・プレビュー・Excelに反映し、「元の設定に戻す」で適用前に戻せる" do
    shown = page_doc(schedule: base_params, adjust: "show")
    doc = page_doc(apply_params(shown, "combined"))

    expect(doc.at_css(".time-schedule__adjust-applied").text).to include("「複数項目を組み合わせる案」で再計算しました。")
    expect(%w[schedule_band_minutes schedule_session_song_minutes schedule_changeover_minutes schedule_prep_minutes
              schedule_cleanup_minutes schedule_break_count schedule_start_time schedule_end_time].map { |id| selected(doc, id) })
      .to eq %w[30分 7分 5 15 15 1 17:00 22:00]
    expect(selected(doc, "schedule_band_overrides_#{solo.id}")).to eq "30分"
    summary = summary_of(doc)
    expect(summary.values_at("所要時間", "終了予定", "余り／超過")).to eq ["299分（4時間59分）", "21:59", "余り1分"]

    # Excelは画面で採用した進行表と一致する。
    get doc.at_css(".time-schedule__download-button")["href"]
    expect(response).to have_http_status(:ok)
    xlsx_summary, rows = xlsx_rows(response.body)
    expect(rows).to eq preview_rows(doc)
    expect(xlsx_summary.first(5)).to eq summary.to_a

    # 元の設定に戻す(戻した後は案を選び直せる)。
    doc = page_doc(Rack::Utils.parse_nested_query(URI(doc.at_css(".time-schedule__revert")["href"]).query))
    expect([selected(doc, "schedule_band_minutes"), selected(doc, "schedule_changeover_minutes"), selected(doc, "schedule_prep_minutes")])
      .to eq %w[40分 10 30]
    expect(summary_of(doc)["余り／超過"]).to eq "106分超過"
    expect(doc.css(".time-schedule__plan").size).to eq 3
  end

  it "各案に表示した終了予定・余り／超過は、その案を適用して再計算した結果と一致し、「要確認」も増えない" do
    shown = page_doc(schedule: base_params, adjust: "show")
    base_warnings = shown.css(".time-schedule__cell--warning").size
    cards = shown.css(".time-schedule__plan")
    expect(cards.size).to eq 3
    cards.each do |card|
      displayed = card.css(".time-schedule__plan-result-item").to_h { |item| [item.at_css("dt").text, item.at_css("dd").text] }
      doc = page_doc(apply_params(shown, card["data-plan"]))
      expect(summary_of(doc).values_at("終了予定", "余り／超過"))
        .to eq(displayed.values_at("変更後の終了予定", "残る余り／超過")), "plan=#{card['data-plan']}"
      expect(doc.css(".time-schedule__cell--warning").size).to be <= base_warnings
    end
  end

  it "案を表示した後に設定を手で変えてから押した古い案は適用せず、今の設定で計算し直す" do
    shown = page_doc(schedule: base_params, adjust: "show")
    edited = base_params.merge(band_minutes: "35", prep_minutes: "20")
    doc = page_doc(apply_params(shown, "combined", schedule: edited))

    expect(doc.at_css(".time-schedule__adjust-notice").text).to include("設定が変わっていたため、調整案は適用していません。")
    expect(doc.at_css(".time-schedule__adjust-applied")).to be_nil
    expect([selected(doc, "schedule_band_minutes"), selected(doc, "schedule_changeover_minutes"), selected(doc, "schedule_prep_minutes")])
      .to eq %w[35分 10 20]
    expect(summary_of(doc)["余り／超過"]).to eq "76分超過"
    expect(doc.at_css(".time-schedule__plans-title").text.strip).to eq "時間の調整案（76分超過）"

    # 存在しない案や要約の無い送信も適用しない。
    doc = page_doc(schedule: base_params, apply_plan: "combined")
    expect(doc.at_css(".time-schedule__adjust-notice")).to be_present
    expect(selected(doc, "schedule_band_minutes")).to eq "40分"
  end

  it "ぴったりなら「予定時間内です」と表示し、調整案のボタンは出さない" do
    doc = page_doc(schedule: base_params.merge(end_time: "23:46"), adjust: "show")
    expect(doc.at_css(".time-schedule__adjust-exact").text).to eq "予定時間内です（余り・超過はありません）。"
    expect(doc.css(".time-schedule__adjust-button, .time-schedule__plan")).to be_empty
  end

  it "余りがあるときは予備時間として残す案も選べ、選んでも設定は変わらない" do
    params = base_params.merge(band_minutes: "30", session_song_minutes: "7", end_time: "23:30")
    shown = page_doc(schedule: params, adjust: "show")
    expect(shown.at_css(".time-schedule__plans-title").text.strip).to eq "時間の調整案（余り36分）"
    expect(shown.css(".time-schedule__plan-title").map(&:text)).to eq %w[演奏時間を延ばす案 転換・休憩に余裕を持たせる案 予備時間として残す案]
    reserve = shown.css(".time-schedule__plan").last
    expect(reserve.at_css(".time-schedule__plan-apply").text.strip).to eq "このまま使う"

    doc = page_doc(apply_params(shown, "reserve", schedule: params))
    expect(doc.at_css(".time-schedule__adjust-applied").text).to include("設定は変えずに、余り36分を予備時間として残します。")
    expect(doc.at_css(".time-schedule__revert")).to be_nil
    expect(summary_of(doc)["余り／超過"]).to eq "余り36分"

    doc = page_doc(apply_params(shown, "extend_performance", schedule: params))
    expect(selected(doc, "schedule_session_song_minutes")).to eq "10分"
    expect(summary_of(doc)["余り／超過"]).to eq "ぴったり（余り0分）"
    expect(doc.at_css(".time-schedule__adjust-exact")).to be_present
  end

  it "妥当な設定で収まらないときは、一番縮む案と残りの不足分を表示する" do
    doc = page_doc(schedule: base_params.merge(end_time: "20:00"), adjust: "show")
    first = doc.css(".time-schedule__plan").first
    expect(first.at_css(".time-schedule__plan-title").text).to eq "複数項目を組み合わせる案"
    expect(first.at_css(".time-schedule__plan-shortfall").text).to eq "それでもあと50分の調整が必要です。"
  end
end
