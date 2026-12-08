require "rails_helper"
require "net/http"
require "zip"

# 「出演順・メンバー」一覧だけで演奏メンバーを決める流れを、375px(タッチ)と1280px(マウス)で通す。
# Gt候補2人を両方採用 → Drを交代で2回演奏 → 2回目を別の位置へ → 再計算 → Excel。
# - 候補の名前を押すだけで採用でき、ページは動かない。ほかの曲の候補にいる同じ人の出演状況も選んだ直後に変わる。
# - 各枠の先頭に「○曲目　17:15」。編集中の予定時刻・再計算後の時刻・Excelの時刻が一致し、手で置いた休憩は直前の枠についていく。
# - エントリーは変わらない(採用は進行表にだけ反映する)。
RSpec.describe "タイムスケジュールの「出演順・メンバー」で演奏メンバーを選ぶ", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "メンバー選択ライブ",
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
  let!(:band_a) do
    created = FactoryBot.create(:song, event: event, song_name: "A曲1", position: position[0] += 1)
    event.event_bands.create!(name: "バンドA", selected_song_ids: [created.id]).tap do |record|
      { "Vocal" => "バンドVo", "Drums" => "バンドDr" }.each { |part, name| record.members.create!(part_name: part, customer: people[name]) }
    end
  end
  let!(:target) { song("ギター2本曲", "Vocal" => %w[ボーカル1], "Guitar" => %w[ギター1 ギター2], "Bass" => %w[ベース], "Drums" => %w[ドラム1 ドラム2]) }
  let!(:other) { song("ほかの曲", "Vocal" => %w[ボーカル2], "Guitar" => %w[ギター1 ギター3], "Bass" => %w[ベース], "Drums" => %w[ドラム3]) }
  let!(:plain) { song("ふつうの曲", "Vocal" => %w[ボーカル2], "Bass" => %w[ベース], "Drums" => %w[ドラム3]) }
  # 出演順は手で指定し、休憩1回を「ふつうの曲」の直後に手で置いた状態から始める。
  let(:params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "20", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "1", cleanup_minutes: "15",
      order: ["s#{target.id}", "s#{plain.id}", "b#{band_a.id}", "s#{other.id}"].join(","), breaks: "s#{plain.id}" }
  end

  def song(name, parts)
    record = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    parts.each do |part, names|
      join_part = FactoryBot.create(:join_part, song: record, join_part_name: part)
      names.each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
    end
    record
  end

  before do
    event.community.update!(owner_id: owner.id)
    visit new_customer_session_path
    fill_in "customer_email", with: owner.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  after do
    browser = page.driver.browser
    browser.execute_cdp("Input.dispatchTouchEvent", type: "touchCancel", touchPoints: [])
    browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
  rescue Selenium::WebDriver::Error::WebDriverError
    nil
  end

  def item(title)
    find(:xpath, "//li[contains(@class, 'time-schedule__order-item')][.//span[contains(@class, 'time-schedule__order-title')][normalize-space(.)='#{title}']]")
  end

  def rect(element)
    page.evaluate_script("(function (el) { var r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, top: r.top, bottom: r.bottom, left: r.left, right: r.right, width: r.width, height: r.height }; })(arguments[0])", element)
  end

  def touch(type, x, y)
    points = type == "touchEnd" || type == "touchCancel" ? [] : [{ x: x.round, y: y.round }]
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: type, touchPoints: points)
  end

  # 行 title のパート part の候補 name を押す。押した行が画面の同じ高さに残り(ページが先頭へ飛ばない)、描き直しを待つ。
  def pick(title, part, name)
    option = item(title).find("[data-part='#{part}'] .time-schedule__pick-option", text: name)
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", option.native)
    before = rect(item(title).native)["top"]
    option.click
    wait_for_lineup
    expect(page.evaluate_script("window.scrollY")).to be > 0
    expect(rect(item(title).native)["top"]).to be_within(4).of(before)
    expect(page).to have_no_css(".time-schedule__order--dragging")
  end

  # 行の [候補名, チェック済みか, 出演状況]。
  def picks(title, part)
    row = Nokogiri::HTML.fragment(item(title)[:outerHTML])
    row.css("[data-part='#{part}'] .time-schedule__pick-option").map do |option|
      [option.at_css(".time-schedule__pick-name").text, option.at_css("input")["checked"].present?, option.at_css(".time-schedule__pick-counts").text]
    end
  end

  def slot_titles
    lineup_doc(page).css(".time-schedule__order-list > [data-order-row]").map do |row|
      row["data-order-row"] == "break" ? "休憩" : row.at_css(".time-schedule__order-title").text.strip
    end
  end

  # 出演枠の先頭の「○曲目　17:15」(休憩は「休憩　17:15」、転換は時刻だけ)と、一覧の開始時刻の列。
  def leads
    lineup_doc(page).css(".time-schedule__lineup .time-schedule__lineup-row").map do |row|
      [row.at_css(".time-schedule__lineup-lead").text.squish, row.at_css("[data-cell='start']")&.text.to_s]
    end
  end

  def download_rows
    href = find(".time-schedule__download-button")["href"]
    uri = URI.join(Capybara.current_session.server.base_url, href)
    cookie = page.driver.browser.manage.all_cookies.map { |c| "#{c[:name]}=#{c[:value]}" }.join("; ")
    response = Net::HTTP.start(uri.host, uri.port) { |http| http.get(uri.request_uri, "Cookie" => cookie) }
    expect(response.code).to eq "200"
    Zip::File.open_buffer(StringIO.new(response.body)) do |zip|
      shared = Nokogiri::XML(zip.read("xl/sharedStrings.xml")).remove_namespaces!.css("si").map { |si| si.css("t").map(&:text).join }
      rows = Nokogiri::XML(zip.read("xl/worksheets/sheet1.xml")).remove_namespaces!.css("sheetData row").map do |row|
        row.css("c").map { |cell| (value = cell.at_css("v")&.text) && cell["t"] == "s" ? shared[value.to_i] : value.to_s }
      end
      header = rows.index { |row| row.first(2) == %w[No. 開始] }
      return rows[(header + 1)..]
    end
  end

  def entry_snapshot
    JoinPartCustomer.joins(:join_part).order(:id).pluck("join_parts.song_id", "join_parts.join_part_name", :customer_id)
  end

  # 375px・1280px で共通の流れ。move_second は「ギター2本曲（2回目）」を「ほかの曲」の後(最後)へ動かす操作。
  def run_flow(&move_second)
    entries = entry_snapshot
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__lineup")
    expect(page).to have_no_css("#time-schedule-members, #time-schedule-overview, [data-overview-open]")
    expect(slot_titles).to eq ["ギター2本曲", "ふつうの曲", "休憩", "🎸 バンドA", "ほかの曲"]
    # 番号のすぐ横に開始時刻。
    expect(leads).to eq [
      ["17:00", "17:00"], ["1曲目 17:15", "17:15"], ["2曲目 17:23", "17:23"], ["休憩 17:31", "17:31"], ["17:41", "17:41"],
      ["3番目 17:51", "17:51"], ["18:11", "18:11"], ["4曲目 18:21", "18:21"], ["18:29", "18:29"]
    ]
    # 候補が重なっているパートだけ候補とチェック。初期表示では採用しない。
    expect(picks("ギター2本曲", "Gt")).to eq [["ギター1", false, "エントリー2曲 → 出演0曲"], ["ギター2", false, "エントリー1曲 → 出演0曲"]]
    expect(picks("ほかの曲", "Gt").first).to eq ["ギター1", false, "エントリー2曲 → 出演0曲"]
    expect(item("ふつうの曲")).to have_no_css(".time-schedule__pick")

    # Gt候補2人を両方採用。ほかの曲の候補にいるギター1の数字もすぐ変わる。
    pick("ギター2本曲", "Gt", "ギター1")
    expect(picks("ほかの曲", "Gt").first).to eq ["ギター1", false, "エントリー2曲 → 出演1曲（1回）"]
    pick("ギター2本曲", "Gt", "ギター2")
    expect(picks("ギター2本曲", "Gt").map { |name, checked, _| [name, checked] }).to eq [["ギター1", true], ["ギター2", true]]
    # Dr は各回1人(別の人を押すと切り替わる)。
    pick("ギター2本曲", "Dr", "ドラム1")
    pick("ギター2本曲", "Dr", "ドラム2")
    expect(picks("ギター2本曲", "Dr").map { |name, checked, _| [name, checked] }).to eq [["ドラム1", false], ["ドラム2", true]]
    expect(page).to have_css("[data-lineup-planned]", text: "予定時刻", count: 1)

    # Drを交代で2回演奏。1回目・2回目が続けて並び、Gtの2人は両方の回に残る。
    within(item("ギター2本曲")) { click_button "交代で2回演奏にする" }
    wait_for_lineup
    expect(slot_titles).to eq ["ギター2本曲（1回目）", "ギター2本曲（2回目）", "ふつうの曲", "休憩", "🎸 バンドA", "ほかの曲"]
    %w[ギター2本曲（1回目） ギター2本曲（2回目）].each do |title|
      expect(picks(title, "Gt").map { |_, checked, _| checked }).to eq [true, true]
    end
    pick("ギター2本曲（1回目）", "Dr", "ドラム1")
    pick("ギター2本曲（2回目）", "Dr", "ドラム2")
    expect(picks("ギター2本曲（1回目）", "Dr").map { |_, checked, _| checked }).to eq [true, false]
    expect(picks("ギター2本曲（2回目）", "Dr").map { |_, checked, _| checked }).to eq [false, true]
    expect(picks("ほかの曲", "Gt").first.last).to eq "エントリー2曲 → 出演1曲（2回）"

    # 2回目を最後へ。休憩は「ふつうの曲」についていく。
    move_second.call
    wait_for_lineup
    expect(slot_titles).to eq ["ギター2本曲（1回目）", "ふつうの曲", "休憩", "🎸 バンドA", "ほかの曲", "ギター2本曲（2回目）"]
    expect(page).to have_css("[data-lineup-planned]", text: "予定時刻", count: 1)
    expect(page).to have_css("[data-lineup-download-stale]", visible: true)
    planned = lineup_rows(page)
    planned_leads = leads
    expect(planned_leads.map(&:first)).to include("1曲目 17:15", "2曲目 17:23", "休憩 17:31", "3番目 17:51", "4曲目 18:21", "5曲目 18:29")

    click_button "この内容で再計算"
    expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順・休憩の位置で再計算しました。")
    expect(page).to have_no_css("[data-lineup-planned]", visible: true)
    expect(lineup_rows(page)).to eq planned
    expect(leads).to eq planned_leads
    expect(slot_titles).to eq ["ギター2本曲（1回目）", "ふつうの曲", "休憩", "🎸 バンドA", "ほかの曲", "ギター2本曲（2回目）"]
    %w[ギター2本曲（1回目） ギター2本曲（2回目）].each do |title|
      expect(lineup_part_names(item(title), "Gt")).to eq %w[ギター1 ギター2]
    end
    expect(lineup_part_names(item("ギター2本曲（1回目）"), "Dr")).to eq %w[ドラム1]
    expect(lineup_part_names(item("ギター2本曲（2回目）"), "Dr")).to eq %w[ドラム2]
    counts = picks("ギター2本曲（2回目）", "Gt").to_h { |name, _, text| [name, text] }
    expect(counts).to eq("ギター1" => "エントリー2曲 → 出演1曲（2回）", "ギター2" => "エントリー1曲 → 出演1曲（2回）")
    expect(picks("ギター2本曲（1回目）", "Dr").map(&:last)).to eq ["エントリー1曲 → 出演1曲（1回）"] * 2

    rows = download_rows
    expect(excel_rows_for_lineup(rows)).to eq lineup_rows(page)
    expect(rows.select { |row| %w[セッション バンド 休憩].include?(row[4]) }.map { |row| [row[0], row[1], row[5].lines.first.chomp] }).to eq [
      ["1", "17:15", "ギター2本曲（1回目）"], ["2", "17:23", "ふつうの曲"], ["", "17:31", "休憩"], ["3", "17:51", "🎸 バンドA"],
      ["4", "18:21", "ほかの曲"], ["5", "18:29", "ギター2本曲（2回目）"]
    ]
    expect(entry_snapshot).to eq entries
  end

  context "375px幅(タッチ)" do
    before do
      use_mobile_viewport(width: 375, height: 812)
      page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
    end

    it "候補の名前を押して採用し、指で2回目を動かして再計算・Excelまで時刻と担当が一致する。横にはみ出さない" do
      run_flow do
        touch_drag_to(item("ギター2本曲（2回目）").find("[data-order-handle]"), item("ほかの曲"), edge: :bottom)
      end
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
      option = rect(item("ギター2本曲（1回目）").first(".time-schedule__pick-option").native)
      expect(option["height"]).to be >= 44
    end
  end

  context "PC幅(1280px)" do
    before { use_desktop_viewport }

    it "候補の名前を押して採用し、「○番目へ」で2回目を動かして再計算・Excelまで時刻と担当が一致する" do
      run_flow do
        within(item("ギター2本曲（2回目）")) { find("[data-order-jump]").select("5番目へ") }
      end
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 1280
    end
  end
end
