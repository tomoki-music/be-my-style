require "rails_helper"
require "zip"

RSpec.describe "イベント詳細のタイムスケジュール作成", type: :request do
  let(:community) { FactoryBot.create(:community) }
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:community_owner) { FactoryBot.create(:customer, name: "コミュニティオーナー") }
  let(:member) { FactoryBot.create(:customer, name: "一般メンバー") }
  let(:drummer) { FactoryBot.create(:customer, name: "ドラム会員") }
  let(:bassist) { FactoryBot.create(:customer, name: "ベース会員") }
  let(:event) do
    FactoryBot.create(
      :event, :event_with_songs, community: community, customer: owner, event_name: "冬セッション",
      event_start_time: Time.zone.local(2030, 1, 12, 17, 0), event_end_time: Time.zone.local(2030, 1, 12, 22, 0),
      event_entry_deadline: Time.zone.local(2030, 1, 5, 18, 0)
    )
  end
  let(:schedule_params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: 40, session_song_minutes: 8, prep_minutes: 15,
      changeover_minutes: 10, break_minutes: 10, break_count: 1, cleanup_minutes: 15 }
  end

  before do
    community.update!(owner_id: community_owner.id)
    [owner, member, drummer, bassist].each { |customer| CommunityCustomer.find_or_create_by!(customer: customer, community: community) }

    event.songs.first.update!(song_name: "セッション曲A", position: 1, performance_start_time: "18:15")
    session = FactoryBot.create(:song, event: event, song_name: "セッション曲B", position: 2)
    { "Drums" => drummer, "Bass" => bassist }.each do |part, customer|
      JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: session, join_part_name: part), customer: customer)
    end
    FactoryBot.create(:join_part, song: FactoryBot.create(:song, event: event, song_name: "未成立の曲", position: 3), join_part_name: "Guitar")
    band_song = FactoryBot.create(:song, event: event, song_name: "バンドの曲", position: 4)
    event.event_bands.create!(name: "固定バンド", selected_song_ids: [band_song.id]).members.create!(part_name: "Drums", customer: drummer)
    event.event_bands.create!(name: "曲なしバンド")
  end

  def read_xlsx(binary)
    Zip::File.open_buffer(StringIO.new(binary)) do |zip|
      shared = Nokogiri::XML(zip.read("xl/sharedStrings.xml")).remove_namespaces!
                       .css("si").map { |si| si.css("t").map(&:text).join }
      sheet_xml = zip.read("xl/worksheets/sheet1.xml")
      rows = Nokogiri::XML(sheet_xml).remove_namespaces!.css("sheetData row").map do |row|
        row.css("c").map do |cell|
          value = cell.at_css("v")&.text
          cell["t"] == "s" && value ? shared[value.to_i] : value.to_s
        end
      end
      return [rows, sheet_xml]
    end
  end

  # プレビューの表を、Excel と同じ形(セル内の改行は "\n")で読む。
  def preview_table(html)
    doc = Nokogiri::HTML(html)
    rows = doc.css(".time-schedule__table tbody tr").map do |tr|
      tr.css("td").map { |td| td.children.map { |node| node.name == "br" ? "\n" : (node["data-cell-members"] ? "" : node.text) }.join.strip }
    end
    summary = doc.css(".time-schedule__summary-item").map { |item| [item.at_css("dt").text.strip, item.at_css("dd").text.strip] }
    [rows, summary]
  end

  it "初期表示はイベントの開始・終了時刻と既定値で、プレビューはまだ出さない。各バンドの持ち時間を個別に選べる" do
    sign_in owner
    get public_event_time_schedule_path(event)

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("#schedule_start_time")["value"]).to eq "17:00"
    expect(doc.at_css("#schedule_end_time")["value"]).to eq "22:00"
    expect(doc.at_css("#schedule_band_minutes option[selected]").text).to eq "30分"
    expect(doc.css("#schedule_band_minutes option").map(&:text)).to include("30分", "40分", "50分")
    expect(doc.css("#schedule_session_song_minutes option").map(&:text)).to include("7分", "8分", "9分", "10分")
    expect(doc.css(".time-schedule__band-name").map(&:text)).to eq %w[固定バンド 曲なしバンド]
    expect(doc.at_css("#schedule_break_count")["min"]).to eq "0"
    expect(response.body).to include("転換は、バンド同士・バンドとセッションが切り替わるところに1回ずつ入れます")
    expect(response.body).to include("セッション曲が続くところの入れ替えは「セッション1曲」の時間に含めます")
    expect(doc.css(".time-schedule__table")).to be_empty
  end

  it "プレビューとExcelは同じ計算結果(時刻・合計・要確認)で、設定値は再計算の画面にも残る。イベントの時刻・曲順は変わらない" do
    sign_in owner
    band = event.event_bands.find_by!(name: "固定バンド")
    params = { schedule: schedule_params.merge(band_overrides: { band.id.to_s => "50" }) }

    expect do
      get public_event_time_schedule_path(event), params: params
    end.not_to(change { [event.reload.event_start_time, event.event_end_time, event.songs.map { |s| [s.id, s.position, s.performance_start_time] }] })
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("#schedule_band_minutes option[selected]").text).to eq "40分"
    expect(doc.at_css("#schedule_band_overrides_#{band.id} option[selected]").text).to eq "50分"
    expect(doc.at_css("#schedule_break_count")["value"]).to eq "1"
    expect(doc.at_css(".time-schedule__preview-button").text.strip).to eq "設定を変えて再計算"

    preview_rows, summary = preview_table(response.body)
    expect(preview_rows.map { |cells| cells[5].lines.first.chomp }).not_to include("未成立の曲")
    # ドラムのある曲B → 同じドラマーの固定バンド → ドラムなしの曲A → 曲なしバンド(末尾) の順で、切り替わり3回。
    expect(preview_rows.select { |cells| %w[セッション バンド].include?(cells[4]) }.map { |cells| cells[5].lines.first.chomp })
      .to eq ["セッション曲B", "🎸 固定バンド", "セッション曲A", "🎸 曲なしバンド"]
    expect(preview_rows.map { |cells| cells[4] }.count("転換")).to eq 3
    expect(preview_rows.detect { |cells| cells[5].start_with?("🎸 固定バンド") }[3]).to eq "50"
    expect(preview_rows.detect { |cells| cells[5].start_with?("🎸 曲なしバンド") }.values_at(3, -1)).to eq %w[40 出演曲未登録]
    # 準備15 + セッション2曲×8 + バンド50+40 + 転換3回×10 + 休憩10 + 片付け15 = 176分
    expect(summary).to include(["所要時間", "176分（2時間56分）"], ["終了予定", "19:56"], ["余り／超過", "余り124分"])

    link = doc.at_css("a.time-schedule__download-button")["href"]
    get link
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq Events::XlsxFormatting::MIME_TYPE
    expect(response.headers["Content-Disposition"]).to include(ERB::Util.url_encode("冬セッション_タイムスケジュール.xlsx"))
    rows, sheet_xml = read_xlsx(response.body)
    expect(rows[0].first).to eq "冬セッション【タイムスケジュール】"
    expect(rows[1].first).to include("2030年1月12日(土) 17:00〜22:00")
    expect(rows[2..6].map { |row| row.values_at(0, 3) }).to eq summary
    header_index = rows.index(%w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr 要確認・メモ])
    expect(rows[(header_index + 1)..]).to eq preview_rows
    expect(sheet_xml).not_to include("<f>")
  end

  it "超過しても演奏を省かず、超過時間を表示する" do
    sign_in owner
    get public_event_time_schedule_path(event), params: { schedule: schedule_params.merge(end_time: "19:00", break_count: 0) }

    preview_rows, summary = preview_table(response.body)
    # 準備15 + 16 + バンド40×2 + 転換30 + 片付け15 = 156分 → 17:00〜19:00(120分)を36分超える。
    expect(summary).to include(["余り／超過", "36分超過"])
    expect(preview_rows.count { |cells| %w[セッション バンド].include?(cells[4]) }).to eq 4
    expect(Nokogiri::HTML(response.body).at_css(".time-schedule__summary-item--over dd").text).to eq "36分超過"
  end

  it "入力に誤りがあればプレビュー・Excelを作らず、理由を表示する" do
    sign_in owner
    bad = schedule_params.merge(start_time: "22:00", end_time: "17:00", break_count: "-1")
    get public_event_time_schedule_path(event), params: { schedule: bad }
    expect(response.body).to include("終了時刻は開始時刻より後にしてください。", "休憩回数は0〜20の整数で入力してください。")
    expect(Nokogiri::HTML(response.body).css(".time-schedule__table")).to be_empty

    get download_public_event_time_schedule_path(event), params: { schedule: bad }
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.media_type).not_to eq Events::XlsxFormatting::MIME_TYPE
  end

  describe "権限(演奏リストと同じ)" do
    let(:admin) { FactoryBot.create(:customer, name: "システム管理者", is_owner: :admin) }
    let(:co_admin) { FactoryBot.create(:customer, name: "管理権限者") }
    let(:other_owner) { FactoryBot.create(:customer, name: "別コミュニティのオーナー") }

    before do
      CommunityOwner.create!(customer: co_admin, community: community)
      FactoryBot.create(:community, owner_id: other_owner.id)
      CommunityCustomer.find_or_create_by!(customer: other_owner, community: community)
    end

    it "作成者・システム管理者・主催コミュニティのオーナー/管理権限者は画面とExcelを使える" do
      [owner, admin, community_owner, co_admin].each do |customer|
        sign_in customer
        get public_event_time_schedule_path(event), params: { schedule: schedule_params }
        expect(response).to have_http_status(:ok)
        get download_public_event_time_schedule_path(event), params: { schedule: schedule_params }
        expect(response.media_type).to eq Events::XlsxFormatting::MIME_TYPE
        sign_out customer
      end
    end

    it "一般メンバーと別コミュニティのオーナーは画面もExcelも使えず、イベント詳細へ戻される" do
      [member, other_owner].each do |customer|
        sign_in customer
        get public_event_time_schedule_path(event), params: { schedule: schedule_params }
        expect(response).to redirect_to(public_event_path(event))
        get download_public_event_time_schedule_path(event), params: { schedule: schedule_params }
        expect(response).to redirect_to(public_event_path(event))
        sign_out customer
      end
    end

    it "未ログインはログイン画面へ送る" do
      get public_event_time_schedule_path(event)
      expect(response).to have_http_status(:redirect)
      expect(response.location).not_to include("time_schedule")
    end
  end
end
