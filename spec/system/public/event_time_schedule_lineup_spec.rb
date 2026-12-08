require "rails_helper"
require "net/http"
require "zip"

# 「出演順・メンバー」一覧(進行表と出演順の編集を1つにしたもの)。バンドとセッションの混在、Vo3人・Gtツイン、
# 2回演奏でDrが交代する曲、手で置いた休憩、出演曲未登録のバンドを、PC幅(マウス)と375px(タッチ)で並べ替えて確かめる。
# - 並べ替えた瞬間に曲名・演奏回・担当者が行ごと動き、時刻・転換は今の編集内容での「予定時刻」に描き直される。
# - 編集中の予定時刻と、再計算後の一覧・Excelで、出演順・休憩の位置・時刻・各回の担当者が一致する。
RSpec.describe "タイムスケジュールの「出演順・メンバー」一覧", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "一覧ライブ",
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
  let(:long_name) { "とても長い名前のギタリストさん" }
  let!(:band_a) do
    band("バンドA", songs: %w[A曲1 A曲2], members: { "Vocal" => "バンドVo", "Guitar" => "バンドGt", "Bass" => "バンドBa", "Drums" => "バンドDr" })
  end
  let!(:twin) { session_song("ツインギター曲", "Vocal" => %w[ボーカル1], "Guitar" => ["ギター1", long_name], "Bass" => %w[ベース], "Drums" => %w[ドラム3]) }
  let!(:chorus) do
    session_song("三声曲", "Vocal" => %w[ボーカル1 ボーカル2 ボーカル3], "Guitar" => %w[ギター1], "Bass" => %w[ベース], "Drums" => %w[ドラム1 ドラム2])
  end
  let!(:plain) { session_song("ふつうの曲", "Vocal" => %w[ボーカル2], "Bass" => %w[ベース], "Drums" => %w[ドラム3]) }
  let!(:unregistered) { band("未登録バンド", songs: [], members: { "Vocal" => "未登録Vo", "Drums" => "未登録Dr" }) }

  let(:members) do
    { chorus.id.to_s => { "Vocal" => { mode: "together", picks: %w[ボーカル1 ボーカル2 ボーカル3].map { |name| people[name].id } },
                          "Drums" => { mode: "double", first: people["ドラム1"].id, second: people["ドラム2"].id } },
      twin.id.to_s => { "Guitar" => { mode: "together", picks: [people["ギター1"].id, people[long_name].id] } } }
  end
  let(:initial_order) { ["b#{band_a.id}", "s#{twin.id}", "s#{chorus.id}-1", "s#{chorus.id}-2", "s#{plain.id}", "b#{unregistered.id}"] }
  # 休憩1回をツインギター曲の直後に手で置いた状態。
  let(:params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "20", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "1", cleanup_minutes: "15",
      members: members, order: initial_order.join(","), breaks: "s#{twin.id}" }
  end

  def session_song(name, parts)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    parts.each do |part, names|
      join_part = FactoryBot.create(:join_part, song: song, join_part_name: part)
      names.each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
    end
    song
  end

  def band(name, songs:, members:)
    created = songs.map { |title| FactoryBot.create(:song, event: event, song_name: title, position: position[0] += 1) }
    event.event_bands.create!(name: name, selected_song_ids: created.map(&:id)).tap do |record|
      members.each { |part, person| record.members.create!(part_name: part, customer: people[person]) }
    end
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
    browser.execute_cdp("Input.dispatchMouseEvent", type: "mouseReleased", x: 0, y: 0, button: "left", buttons: 0, clickCount: 1)
    browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
  rescue Selenium::WebDriver::Error::WebDriverError
    nil
  end

  def visit_schedule
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__lineup")
  end

  def item(title)
    find(:xpath, "//li[contains(@class, 'time-schedule__order-item')][.//span[contains(@class, 'time-schedule__order-title')][normalize-space(.)='#{title}']]")
  end

  # 並べ替える行(出演枠・休憩)の [内容, Dr]。休憩は「休憩」。
  def editor_lineup
    lineup_doc(page).css(".time-schedule__order-list > [data-order-row]").map do |row|
      next "休憩" if row["data-order-row"] == "break"

      [row.at_css(".time-schedule__order-title").text.strip, lineup_part_names(row, "Dr").first]
    end
  end

  def rect(element)
    page.evaluate_script("(function (el) { var r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, top: r.top, bottom: r.bottom, left: r.left, right: r.right, width: r.width, height: r.height }; })(arguments[0])", element)
  end

  def touch(type, x, y)
    points = type == "touchEnd" || type == "touchCancel" ? [] : [{ x: x.round, y: y.round }]
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: type, touchPoints: points)
  end

  def mouse(type, x, y, buttons:)
    page.driver.browser.execute_cdp("Input.dispatchMouseEvent", type: type, x: x.round, y: y.round, button: "left",
                                                                buttons: buttons, clickCount: type == "mouseMoved" ? 0 : 1)
  end

  # 運ぶ先が画面の上端(自動スクロールの範囲)に入らないよう、運ぶ先を画面の上から200pxの位置に出してからつかむ。
  def mouse_drag(handle, target)
    page.execute_script("arguments[0].scrollIntoView({ block: 'start' }); window.scrollBy(0, -200)", target.native)
    from = rect(handle.native)
    from["y"] = from["top"] + 24 # 候補の欄で行が縦に長いので、ハンドルの上の方をつかむ
    to_y = rect(target.native)["top"] + 4
    mouse("mouseMoved", from["x"], from["y"], buttons: 0)
    mouse("mousePressed", from["x"], from["y"], buttons: 1)
    8.times do |i|
      mouse("mouseMoved", from["x"], from["y"] + ((to_y - from["y"]) * (i + 1) / 8.0), buttons: 1)
      sleep 0.02
    end
    mouse("mouseReleased", from["x"], to_y, buttons: 0)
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
      return [rows[header], rows[(header + 1)..]]
    end
  end

  # 一覧とExcelの進行表が、見出し・行(時刻・区分・内容・各パートの担当・メモ)まで一致する。
  def expect_excel_matches_lineup
    headers, rows = download_rows
    expect(headers).to eq lineup_headers(page)
    expect(excel_rows_for_lineup(rows)).to eq lineup_rows(page)
    rows
  end

  # 編集中: 見出しに「予定時刻」、下に再計算の案内。時刻・転換は今の順番で描き直されている。
  def expect_edited_state
    wait_for_lineup
    expect(page).to have_css(".time-schedule__lineup--edited")
    expect(page).to have_css("[data-lineup-planned]", text: "予定時刻", count: 1)
    expect(page).to have_css("[data-lineup-edited]", text: "時刻は今の編集内容での予定です。")
    expect(page).to have_css("[data-lineup-download-stale]", text: "編集した内容はまだExcelに反映されていません。")
    expect(page).to have_css(".time-schedule__order-list [data-cell='start']", minimum: 1)
    expect(page).to have_no_text("再計算で確定")
  end

  # 再計算後のページに切り替わったことを待つ(切り替わる前の一覧を読まないため)。
  def expect_applied_state
    expect(page).to have_no_css(".time-schedule__lineup--edited")
    expect(page).to have_no_css("[data-lineup-planned]", visible: true)
    expect(page).to have_no_css("[data-lineup-edited]", visible: true)
    expect(page).to have_no_css("[data-lineup-download-stale]", visible: true)
    expect(page).to have_css(".time-schedule__row--changeover", minimum: 1)
  end

  def background(element)
    page.evaluate_script("getComputedStyle(arguments[0]).backgroundColor", element.native)
  end

  context "PC幅(1280px)" do
    before do
      use_desktop_viewport
      visit_schedule
    end

    it "パートの列がそろい、区分の色・未登録バンドの固定メンバーが出る。マウスとボタンで並べ替えると担当者も一緒に動き、再計算後の一覧とExcelが一致する" do
      expect(page).to have_css(".time-schedule__lineup-head", text: "曲名／バンド名")
      expect(page).to have_no_css(".time-schedule__table")
      expect(editor_lineup).to eq [
        ["🎸 バンドA", "バンドDr"], ["ツインギター曲", "ドラム3"], "休憩", ["三声曲（1回目）", "ドラム1"], ["三声曲（2回目）", "ドラム2"],
        ["ふつうの曲", "ドラム3"], ["🎸 未登録バンド", "未登録Dr"]
      ]
      # 区分の色と文字。
      expect(background(item("🎸 バンドA"))).to eq "rgb(245, 240, 255)"
      expect(background(item("ツインギター曲"))).to eq "rgb(239, 246, 255)"
      expect(item("🎸 バンドA").find("[data-cell='kind']").text).to eq "バンド"
      expect(item("ツインギター曲").find("[data-cell='kind']").text).to eq "セッション"
      expect(background(first(".time-schedule__row--break"))).to eq "rgb(255, 243, 205)"
      expect(background(first(".time-schedule__row--changeover"))).to eq "rgb(245, 245, 245)"
      # 出演曲未登録のバンドも固定メンバーを出す。
      expect(item("🎸 未登録バンド").find("[data-part='Vo']")).to have_text("未登録Vo")
      expect(item("🎸 未登録バンド").find("[data-cell='memo']")).to have_text("出演曲未登録")
      # 複数人は1人ずつ・長い名前も折り返して読める。担当は内容欄に重ねない。
      expect(lineup_part_names(item("三声曲（1回目）"), "Vo")).to eq %w[ボーカル1 ボーカル2 ボーカル3]
      expect(lineup_part_names(item("ツインギター曲"), "Gt")).to eq ["ギター1", long_name]
      expect(find(".time-schedule__lineup")).to have_no_text("担当：")
      # Vo〜Dr の列は全行で同じ位置(見出しとも同じ)。
      %w[Vo Gt Ba Dr].each_with_index do |part, index|
        lefts = all(".time-schedule__order-list [data-order-row='slot'] [data-part='#{part}']").map { |cell| rect(cell.native)["left"].round }
        head = rect(all(".time-schedule__lineup-head > span")[3 + index].native)["left"].round
        expect(lefts.uniq).to eq([head]), "#{part}: #{lefts.inspect} / head #{head}"
      end
      # 押しやすい大きさ。
      sizes = all(".time-schedule__order-move, .time-schedule__order-jump, .time-schedule__order-handle").map { |el| rect(el.native) }
      expect(sizes.map { |size| size["height"] }.min).to be >= 48
      font = page.evaluate_script("getComputedStyle(document.querySelector('.time-schedule__order-move')).fontSize")
      expect(font.to_f).to be >= 16
      expect(rect(find(".time-schedule__order-apply").native)["height"]).to be >= 52
      expect(rect(find(".time-schedule__preview-button").native)["height"]).to be >= 52
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 1280
      before_rows = expect_excel_matches_lineup
      expect(before_rows.find { |row| row[5].start_with?("三声曲（2回目）") }[9]).to eq "ドラム2"

      # マウスで「三声曲（2回目）」をツインギター曲の前へ。担当(Dr ドラム2)も一緒に動き、休憩はツインギター曲についていく。
      mouse_drag(item("三声曲（2回目）").find("[data-order-handle]"), item("ツインギター曲"))
      expect(editor_lineup).to eq [
        ["🎸 バンドA", "バンドDr"], ["三声曲（2回目）", "ドラム2"], ["ツインギター曲", "ドラム3"], "休憩", ["三声曲（1回目）", "ドラム1"],
        ["ふつうの曲", "ドラム3"], ["🎸 未登録バンド", "未登録Dr"]
      ]
      expect_edited_state
      expect(item("三声曲（2回目）").find(".time-schedule__order-number").text).to eq "2"

      # ボタンでも。未登録バンドを1番目へ、ふつうの曲を上へ。バンドは1枠のまま動く。
      within(item("🎸 未登録バンド")) { find("[data-order-jump]").select("1番目へ") }
      wait_for_lineup
      within(item("ふつうの曲")) { click_button "上へ" }
      expected = [
        ["🎸 未登録バンド", "未登録Dr"], ["🎸 バンドA", "バンドDr"], ["三声曲（2回目）", "ドラム2"], ["ツインギター曲", "ドラム3"], "休憩",
        ["ふつうの曲", "ドラム3"], ["三声曲（1回目）", "ドラム1"]
      ]
      expect(editor_lineup).to eq expected
      expect_edited_state
      planned = lineup_rows(page)

      click_button "この内容で再計算"
      expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順・休憩の位置で再計算しました。")
      expect_applied_state
      expect(editor_lineup).to eq expected
      expect(lineup_rows(page).map { |cells| cells[4] }).to eq %w[準備 バンド 転換 バンド 転換 セッション セッション 休憩 セッション セッション 片付け]
      # 編集中の予定時刻は、再計算後の時刻と同じ。
      expect(lineup_rows(page)).to eq planned
      rows = expect_excel_matches_lineup
      expect(rows.find { |row| row[5].start_with?("三声曲（2回目）") }.values_at(0, 6, 9)).to eq ["3", "ボーカル1\nボーカル2\nボーカル3", "ドラム2"]
      expect(rows.find { |row| row[5].start_with?("三声曲（1回目）") }.values_at(0, 9)).to eq %w[6 ドラム1]
    end
  end

  context "375px幅(タッチ)" do
    before do
      use_mobile_viewport(width: 375, height: 812)
      page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
      visit_schedule
    end

    it "「曲名 → パートと名前 → 操作」の順で横にはみ出さない。指とボタンで並べ替え、「設定を変えて再計算」でも一覧とExcelが一致する" do
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
      expect(page).to have_no_css(".time-schedule__lineup-head")
      row = item("三声曲（2回目）")
      title = rect(row.find(".time-schedule__order-title").native)
      parts = rect(row.find(".time-schedule__lineup-parts").native)
      controls = rect(row.find(".time-schedule__order-controls").native)
      expect(title["bottom"]).to be <= parts["top"]
      expect(parts["bottom"]).to be <= controls["top"]
      expect(%w[Vo Gt Ba Dr].map { |part| lineup_part_names(row, part) }).to eq [%w[ボーカル1 ボーカル2 ボーカル3], %w[ギター1], %w[ベース], %w[ドラム2]]
      # 長い名前は行の中で折り返す。
      long = rect(item("ツインギター曲").find(".time-schedule__pick-name", text: long_name).native)
      expect(long["right"]).to be <= rect(item("ツインギター曲").native)["right"]
      # 操作は高さ48px以上で、隣のボタンと離れている。
      up, down, jump = row.all(".time-schedule__order-move, .time-schedule__order-jump").map { |el| rect(el.native) }
      expect([up, down, jump].map { |box| box["height"] }.min).to be >= 48
      expect(down["left"] - up["right"]).to be >= 8
      expect(jump["left"] - down["right"]).to be >= 8
      expect(rect(row.find("[data-order-handle]").native)["width"]).to be >= 48

      # 指で「三声曲（2回目）」をツインギター曲の前へ。
      touch_drag_to(row.find("[data-order-handle]"), item("ツインギター曲"))
      expect(editor_lineup.first(4)).to eq [["🎸 バンドA", "バンドDr"], ["三声曲（2回目）", "ドラム2"], ["ツインギター曲", "ドラム3"], "休憩"]
      expect_edited_state
      # 並べ替え中は、再計算のボタンが画面の下に残る。
      apply = rect(find(".time-schedule__order-apply").native)
      expect(apply["bottom"]).to be <= page.evaluate_script("window.innerHeight")

      within(item("三声曲（1回目）")) { click_button "下へ" }
      wait_for_lineup
      within(item("🎸 バンドA")) { find("[data-order-jump]").select("6番目へ") }
      expected = [
        ["三声曲（2回目）", "ドラム2"], ["ツインギター曲", "ドラム3"], "休憩", ["ふつうの曲", "ドラム3"], ["三声曲（1回目）", "ドラム1"],
        ["🎸 未登録バンド", "未登録Dr"], ["🎸 バンドA", "バンドDr"]
      ]
      expect(editor_lineup).to eq expected
      expect_edited_state
      planned = lineup_rows(page)

      click_button "設定を変えて再計算"
      expect_applied_state
      expect(editor_lineup).to eq expected
      expect(lineup_rows(page)).to eq planned
      rows = expect_excel_matches_lineup
      expect(rows.map { |cells| cells[4] }).to eq %w[準備 セッション セッション 休憩 セッション セッション 転換 バンド 転換 バンド 片付け]
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
    end
  end
end
