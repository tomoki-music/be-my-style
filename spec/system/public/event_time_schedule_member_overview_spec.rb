require "rails_helper"
require "net/http"
require "zip"

# 「演奏メンバーを調整」でVo候補4人から同じ回に出演する人を選び、横の一覧(曲別・人別)と候補の件数が編集中に
# 数え直されること、再計算後の一覧・進行表・Excelがその途中経過と一致することを、PC幅と375pxで確かめる。
RSpec.describe "タイムスケジュールの演奏メンバー一覧(曲別・人別)", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "メンバー一覧ライブ",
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
  # 名前の上限(20文字)いっぱいの候補を混ぜる。
  let(:long_name) { "ベンジャミン・タカハシ・ヴァンデンベルグ" }
  let(:vocals) { ["ボーカル1", "ボーカル2", "ボーカル3", long_name] }
  let(:long_title) { "とても長い曲名のバラード〜夜明けの向こうで君を待つ〜（アコースティック・バージョン）" }
  let!(:target) { song(long_title, "Vocal" => vocals, "Bass" => ["ベース"], "Drums" => %w[ドラム1 ドラム2]) }
  # ボーカル3 はほかの曲にすでに採用されている(候補1人の曲)。
  let!(:other) { song("曲E", "Vocal" => ["ボーカル3"], "Drums" => ["ドラム3"], "Bass" => ["ベース"]) }
  let!(:band_a) do
    created = FactoryBot.create(:song, event: event, song_name: "A曲1", position: position[0] += 1)
    event.event_bands.create!(name: "バンドA", selected_song_ids: [created.id]).tap do |record|
      record.members.create!(part_name: "Drums", customer: people["ドラム4"])
      record.members.create!(part_name: "Vocal", display_name: "ボーカル1") # 表示名だけの出演者(会員のボーカル1とは別)
    end
  end
  let(:base_params) do
    { start_time: "17:00", end_time: "18:00", band_minutes: "30", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "0", cleanup_minutes: "15" }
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
    # 未成立の曲(Ba が募集中のまま)。long_name のエントリー数には入るが、採用回数には入らない。
    song("未成立曲", "Vocal" => [long_name], "Bass" => [])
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

  def dom(key, suffix)
    "schedule_members_#{target.id}_#{key}_#{suffix}"
  end

  def pick(name)
    dom("vocal", "pick_#{people[name].id}")
  end

  def vocal_part
    find("[data-member-song='#{target.id}'] [data-member-part='Vocal']")
  end

  # 候補のチェック欄の「名前 => 件数」。
  def pick_counts
    vocal_part.all(".time-schedule__member-pick", visible: :all).to_h do |label|
      [label.find(".time-schedule__member-pick-name", visible: :all).text(:all), label.find(".time-schedule__member-counts", visible: :all).text(:all)]
    end
  end

  # 一覧の今の内容(JSで描き直したものも、再計算後にサーバーが出したものも同じ形で読む)。
  def overview_songs
    all(".time-schedule__overview-song", visible: :all).map do |item|
      [item.find(".time-schedule__overview-song-title", visible: :all).text(:all),
       item.all(".time-schedule__overview-part", visible: :all).map { |part| part.all("span", visible: :all).map { |span| span.text(:all) }.join(" ") },
       item[:class].include?("--pending")]
    end
  end

  def overview_people
    all(".time-schedule__overview-person", visible: :all).to_h do |details|
      [details.find(".time-schedule__overview-person-name", visible: :all).text(:all),
       [details.find(".time-schedule__overview-person-counts", visible: :all).text(:all),
        details.all(".time-schedule__overview-person-items li", visible: :all).map { |item| item.text(:all) }]]
    end
  end

  def counts(name)
    overview_people.fetch(name).first
  end

  def slots
    preview_rows.select { |cells| %w[セッション バンド].include?(cells[4]) }
                .map { |cells| [cells[5].lines.first.chomp, cells[9], cells[5].lines[1].to_s.strip, cells[3]] }
  end

  def preview_rows
    Nokogiri::HTML(page.html).css(".time-schedule__table tbody tr").map do |tr|
      tr.css("td").map { |td| td.children.map { |node| node.name == "br" ? "\n" : (node["data-cell-members"] ? "" : node.text) }.join.strip }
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
    JoinPartCustomer.joins(:join_part).where(join_parts: { song_id: event.songs.select(:id) }).order(:id).pluck(:id, :join_part_id, :customer_id)
  end

  def no_horizontal_scroll
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= page.evaluate_script("window.innerWidth")
  end

  def item(title)
    find(:xpath, "//li[contains(@class, 'time-schedule__order-item')][.//span[contains(@class, 'time-schedule__order-title')][normalize-space(.)='#{title}']]")
  end

  def editor_titles
    all(".time-schedule__order-item .time-schedule__order-title").map(&:text)
  end

  def rect(element)
    page.evaluate_script("(function (el) { var r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, top: r.top, bottom: r.bottom }; })(arguments[0])", element)
  end

  def touch(type, x, y)
    points = type == "touchEnd" || type == "touchCancel" ? [] : [{ x: x.round, y: y.round }]
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: type, touchPoints: points)
  end

  def touch_drag(handle, to_y, steps: 10)
    from = rect(handle)
    touch("touchStart", from["x"], from["y"])
    dy = (to_y - from["y"]) / steps.to_f
    steps.times do |i|
      touch("touchMove", from["x"], from["y"] + dy * (i + 1))
      sleep 0.02
    end
    touch("touchEnd", 0, 0)
  end

  it "PC幅: チェックで3人→4人→1人と選び直すと一覧と件数がすぐ変わり、Vo3人＋Dr交代は再計算後の一覧・進行表・Excelと一致する" do
    before_entries = entry_snapshot
    visit public_event_time_schedule_path(event, schedule: base_params)
    expect(page).to have_css(".time-schedule__preview")
    use_desktop_viewport(width: 1280, height: 900)

    # 一覧は調整欄の横に出ていて、調整の要らない曲(曲E)も載る。選ぶ前の対象曲は要調整。
    expect(page).to have_css(".time-schedule__overview", visible: true)
    expect(page).to have_no_css(".time-schedule__overview-toggle", visible: true)
    expect(overview_songs).to eq [
      [long_title, ["Vo 要調整（候補：ボーカル1・ボーカル2・ボーカル3・#{long_name}）", "Ba ベース", "Dr 要調整（候補：ドラム1・ドラム2）"], true],
      ["曲E", ["Vo ボーカル3", "Ba ベース", "Dr ドラム3"], false]
    ]
    # ほかの曲にすでに採用されているボーカル3と、出演0回の候補を同じ欄で比べられる。
    select "同じ回に出演（人数をチェックで選ぶ）", from: dom("vocal", "mode")
    expect(pick_counts).to eq("ボーカル1" => "エントリー1曲 → 出演0曲", "ボーカル2" => "エントリー1曲 → 出演0曲",
                              "ボーカル3" => "エントリー2曲 → 出演1曲（1回）", long_name => "エントリー2曲 → 出演0曲")
    find(".time-schedule__overview-tab", text: "人別の出演状況").click
    expect(page).to have_css(".time-schedule__overview-scope", text: "今の進行表に載るセッション曲の演奏回")
    expect(overview_people.fetch(long_name).last).to eq ["#{long_title}［Vo］：採用なし（要調整あり）", "未成立曲［Vo］：未成立（進行表に載りません）"]
    expect(overview_people.fetch("ドラム4")).to eq ["エントリー0曲 → 出演0曲・バンド1", ["🎸 バンドA［Dr］：バンド出演"]]
    expect(overview_people.keys.count("ボーカル1")).to eq 1
    expect(overview_people.fetch("ボーカル1").last).not_to include(a_string_including("バンド"))

    # 3人 → 4人 → 1人。チェックのたびに一覧・件数が変わり、外すと元に戻る。
    vocals.first(3).each { |name| check pick(name) }
    expect(vocal_part).to have_css("[data-member-together]", text: "3人で1回演奏")
    expect(page).to have_css("[data-overview-dirty]", visible: true)
    expect(counts("ボーカル3")).to eq "エントリー2曲 → 出演2曲（2回）"
    expect(pick_counts["ボーカル1"]).to eq "エントリー1曲 → 出演1曲（1回）"
    check pick(long_name)
    expect(vocal_part).to have_css("[data-member-together]", text: "4人で1回演奏")
    expect(counts(long_name)).to eq "エントリー2曲 → 出演1曲（1回）"
    expect(find("option[data-person-id='#{people['ドラム1'].id}']", match: :first, visible: :all).text(:all)).to eq "ドラム1：エントリー1曲 → 出演0曲"
    find(".time-schedule__overview-tab", text: "曲別の演奏メンバー").click
    expect(overview_songs.first[1].first).to eq "Vo ボーカル1・ボーカル2・ボーカル3・#{long_name}"
    uncheck pick(long_name)
    uncheck pick("ボーカル2")
    uncheck pick("ボーカル3")
    expect(vocal_part).to have_css("[data-member-together]", text: "1人で演奏")
    expect(overview_songs.first[1].first).to eq "Vo ボーカル1"
    expect(pick_counts).to eq("ボーカル1" => "エントリー1曲 → 出演1曲（1回）", "ボーカル2" => "エントリー1曲 → 出演0曲",
                              "ボーカル3" => "エントリー2曲 → 出演1曲（1回）", long_name => "エントリー2曲 → 出演0曲")

    # 1人のまま再計算すると、1枠8分で選んだ人だけが載る。
    select "1人に絞る・1回演奏", from: dom("drums", "mode")
    select "ドラム1", from: dom("drums", "first")
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__table td", text: "担当：Vo ボーカル1／Ba ベース／Dr ドラム1")
    expect(slots.select { |row| row[0].start_with?("とても長い曲名") }).to eq [[long_title, "ドラム1", "担当：Vo ボーカル1／Ba ベース／Dr ドラム1", "8"]]
    expect(download_rows).to eq preview_rows

    # Vo3人＋Dr交代。編集中の一覧と、再計算後にサーバーが出した一覧が一致する。
    check pick("ボーカル2")
    check pick("ボーカル3")
    select "交代・2回演奏（各回1人ずつ）", from: dom("drums", "mode")
    select "ドラム2", from: dom("drums", "second")
    expect(overview_songs.first(2)).to eq [
      ["#{long_title}（1回目）", ["Vo ボーカル1・ボーカル2・ボーカル3", "Ba ベース", "Dr ドラム1"], false],
      ["#{long_title}（2回目）", ["Vo ボーカル1・ボーカル2・ボーカル3", "Ba ベース", "Dr ドラム2"], false]
    ]
    editing = [overview_songs, overview_people, pick_counts]
    expect(editing[1].transform_values(&:first)).to include(
      "ボーカル1" => "エントリー1曲 → 出演1曲（2回）", "ボーカル2" => "エントリー1曲 → 出演1曲（2回）", "ボーカル3" => "エントリー2曲 → 出演2曲（3回）",
      long_name => "エントリー2曲 → 出演0曲", "ドラム1" => "エントリー1曲 → 出演1曲（1回）", "ドラム2" => "エントリー1曲 → 出演1曲（1回）"
    )
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__table td", text: "（2回目）")
    expect(page).to have_no_css("[data-overview-dirty]", visible: true)
    expect([overview_songs, overview_people, pick_counts]).to eq editing
    rows = slots.select { |row| row[0].start_with?("とても長い曲名") }
    expect(rows.map { |row| row.values_at(0, 1, 3) }).to eq [["#{long_title}（1回目）", "ドラム1", "8"], ["#{long_title}（2回目）", "ドラム2", "8"]]
    expect(rows.sum { |row| row[3].to_i }).to eq 16
    expect(rows.map { |row| row[2] }.uniq.size).to eq 2
    expect(rows.map { |row| row[2] }).to all(include("Vo ボーカル1・ボーカル2・ボーカル3（3人）"))
    excel = download_rows
    expect(excel).to eq preview_rows
    # Excelの各回の担当行: Voは両方の回、Drは各回1人。
    expect(excel.select { |cells| cells[5].start_with?("とても長い曲名") }.map { |cells| [cells[5], cells[9]] }).to eq [
      ["#{long_title}（1回目）\n担当：Vo ボーカル1・ボーカル2・ボーカル3（3人）／Ba ベース／Dr ドラム1", "ドラム1"],
      ["#{long_title}（2回目）\n担当：Vo ボーカル1・ボーカル2・ボーカル3（3人）／Ba ベース／Dr ドラム2", "ドラム2"]
    ]
    expect(entry_snapshot).to eq before_entries
  end

  it "375px: 一覧は下から開くパネルで編集位置を動かさず、ドラッグ・両方の再計算・調整案の適用と取消・Excelを経ても担当と演奏回が一致する" do
    before_entries = entry_snapshot
    visit public_event_time_schedule_path(event, schedule: base_params)
    expect(page).to have_css(".time-schedule__preview")
    use_mobile_viewport(width: 375, height: 812)
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
    expect(page.evaluate_script("window.innerWidth")).to eq 375

    select "同じ回に出演（人数をチェックで選ぶ）", from: dom("vocal", "mode")
    page.execute_script("document.getElementById(arguments[0]).scrollIntoView({ block: 'center' })", pick("ボーカル3"))
    check pick("ボーカル1")
    check pick("ボーカル3")
    check pick(long_name)
    no_horizontal_scroll

    # パネルを開いて件数を見て、閉じてもスクロール位置(編集位置)は変わらない。
    toggle = find(".time-schedule__overview-toggle", visible: true)
    scroll_before = page.evaluate_script("window.scrollY")
    toggle.click
    expect(page).to have_css(".time-schedule__overview.is-open")
    # 開くアニメーション(0.2秒)が終わるのを待ってから位置を見る。
    sheet_bottom = -> { rect(find(".time-schedule__overview").native)["bottom"] }
    Timeout.timeout(3) { sleep 0.05 until sheet_bottom.call <= 812.5 }
    expect(sheet_bottom.call).to be <= 812.5
    find(".time-schedule__overview-tab", text: "人別の出演状況").click
    expect(counts("ボーカル3")).to eq "エントリー2曲 → 出演2曲（2回）"
    find(".time-schedule__overview-person[data-person='#{people[long_name].id}'] summary").click
    expect(page).to have_css(".time-schedule__overview-person[open] li", text: "未成立曲［Vo］：未成立（進行表に載りません）")
    no_horizontal_scroll
    find(".time-schedule__overview-close").click
    expect(page).to have_no_css(".time-schedule__overview.is-open")
    expect(page.evaluate_script("window.scrollY")).to eq scroll_before
    # 長い名前の候補も、チェック欄の中で折り返して収まる。
    label = find(".time-schedule__member-pick", text: long_name)
    expect(label.find(".time-schedule__member-pick-name").native.size.width).to be <= label.native.size.width

    select "交代・2回演奏（各回1人ずつ）", from: dom("drums", "mode")
    select "ドラム1", from: dom("drums", "first")
    select "ドラム2", from: dom("drums", "second")
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__table td", text: "（2回目）")
    no_horizontal_scroll
    second_title = "#{long_title}（2回目）"
    first_title = "#{long_title}（1回目）"
    expected_line = ->(drum) { "担当：Vo ボーカル1・ボーカル3・#{long_name}（3人）／Ba ベース／Dr #{drum}" }
    expect(slots).to include([first_title, "ドラム1", expected_line.call("ドラム1"), "8"], [second_title, "ドラム2", expected_line.call("ドラム2"), "8"])

    # 2回目だけを一覧の最後へ指で運び、「この順番で再計算」。
    find(".time-schedule__order-summary").click
    last_title = editor_titles.last
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", item(last_title).native)
    touch_drag(item(second_title).find("[data-order-handle]"), rect(item(last_title).native)["bottom"] - 4)
    expect(editor_titles.last).to eq second_title
    moved = editor_titles
    click_button "この順番で再計算"
    expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順で再計算しました。")
    expect(slots.map(&:first)).to eq moved
    expect(slots.last).to eq [second_title, "ドラム2", expected_line.call("ドラム2"), "8"]
    expect(download_rows).to eq preview_rows
    manual = slots

    # 「設定を変えて再計算」でも出演順と担当はそのまま。
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__table td", text: "（2回目）")
    expect(slots).to eq manual

    # 時間の調整案を適用・取消しても、担当・演奏回・出演順はそのまま(時間の列だけ変わりうる)。
    find(".time-schedule__adjust-button").click
    first(".time-schedule__plan-apply").click
    expect(page).to have_css(".time-schedule__adjust-applied")
    expect(slots.map { |row| row.first(3) }).to eq manual.map { |row| row.first(3) }
    expect(vocal_part.all("[data-member-pick]", visible: :all).select(&:checked?).map(&:value)).to eq [people["ボーカル1"], people["ボーカル3"], people[long_name]].map { |c| c.id.to_s }
    expect(download_rows).to eq preview_rows
    click_link "元の設定に戻す"
    expect(page).to have_no_css(".time-schedule__adjust-applied")
    expect(slots).to eq manual
    expect(download_rows).to eq preview_rows
    expect(entry_snapshot).to eq before_entries
  end
end
