require "rails_helper"
require "net/http"
require "zip"

# 375px・タッチで「演奏メンバーを調整」を操作し、候補選択 → 再計算 → 2回目だけドラッグ → 時間の調整案の適用・取消 →
# Excel まで、採用結果と出演順が引き継がれること。計算の詳細は service spec、表示とExcelの細部は request spec。
RSpec.describe "タイムスケジュールの演奏メンバーを調整(画面操作)", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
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
  let!(:target) { song("曲D", "Vocal" => %w[ボーカル1 ボーカル2], "Drums" => %w[ドラム1 ドラム2], "Bass" => ["ベース"]) }
  let!(:other) { song("曲E", "Vocal" => ["ボーカル3"], "Drums" => ["ドラム3"], "Bass" => ["ベース"]) }
  let!(:band_a) do
    created = FactoryBot.create(:song, event: event, song_name: "A曲1", position: position[0] += 1)
    event.event_bands.create!(name: "バンドA", selected_song_ids: [created.id]).tap do |record|
      record.members.create!(part_name: "Drums", customer: people["ドラム4"])
    end
  end
  # 18:00終了で超過させ、時間の調整案を出す。
  let(:base_params) do
    { start_time: "17:00", end_time: "18:00", band_minutes: "30", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "0", cleanup_minutes: "15" }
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

  def field(key, slot)
    "schedule_members_#{target.id}_#{key}_#{slot}"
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

  # セッション・バンド行の [内容1行目, ドラム, 担当行]。
  def slots
    preview_rows.select { |cells| %w[セッション バンド].include?(cells[4]) }
                .map { |cells| [cells[5].lines.first.chomp, cells[9], cells[5].lines[1].to_s.strip] }
  end

  def summary
    all(".time-schedule__summary-item").to_h { |item| [item.find("dt").text.strip, item.find("dd").text.strip] }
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

  def no_horizontal_scroll
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
  end

  it "候補を選んで再計算 → 2回目だけをドラッグ → 調整案の適用・取消 → Excel まで、担当と出演順を引き継ぐ" do
    visit public_event_time_schedule_path(event, schedule: base_params)
    expect(page).to have_css(".time-schedule__preview")
    use_mobile_viewport(width: 375, height: 812)
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
    expect(page.evaluate_script("window.innerWidth")).to eq 375

    # 選ぶ前: 1枠で、Vo・Drは要調整。
    expect(page).to have_css(".time-schedule__members-chip--pending", text: "要調整2件")
    expect(slots.find { |row| row[0] == "曲D" }[1]).to eq "要調整（候補：ドラム1・ドラム2）"
    before_end = summary["終了予定"]
    no_horizontal_scroll

    # Vo・Gt は「同じ回に出演」でチェック欄、Ba・Dr にはその選択肢が無い。2回演奏なら「1回目/2回目」。
    expect(page).to have_no_field(field("vocal", "second"))
    select "同じ回に出演（人数をチェックで選ぶ）", from: field("vocal", "mode")
    check field("vocal", "pick_#{people['ボーカル1'].id}")
    check field("vocal", "pick_#{people['ボーカル2'].id}")
    within(find("[data-member-song='#{target.id}'] [data-member-part='Vocal']")) do
      expect(page).to have_css("[data-member-together]", text: "2人で1回演奏（ツイン）")
      expect(page).to have_no_field(field("vocal", "second"))
    end
    within(find("[data-member-song='#{target.id}'] [data-member-part='Drums']")) do
      expect(page).to have_no_select(field("drums", "mode"), with_options: ["同じ回に出演（人数をチェックで選ぶ）"])
    end
    select "交代・2回演奏（各回1人ずつ）", from: field("drums", "mode")
    select "ドラム1", from: field("drums", "first")
    select "ドラム2", from: field("drums", "second")
    no_horizontal_scroll
    click_button "設定を変えて再計算"

    expect(page).to have_no_css(".time-schedule__members-chip--pending")
    expect(page).to have_css(".time-schedule__member-rounds li", text: "2回目：Vo ボーカル1・ボーカル2・Dr ドラム2")
    expect(summary["内訳"]).to include("セッション3枠（1曲は2回演奏）×8分")
    expect(summary["演奏メンバー"]).to include("調整済み")
    after_slots = slots
    expect(after_slots).to include(
      ["曲D（1回目）", "ドラム1", "担当：Vo ボーカル1・ボーカル2（ツイン）／Ba ベース／Dr ドラム1"],
      ["曲D（2回目）", "ドラム2", "担当：Vo ボーカル1・ボーカル2（ツイン）／Ba ベース／Dr ドラム2"]
    )
    no_horizontal_scroll

    # 「曲D（2回目）」だけを一覧の最後へ指で運び、1回目とは離れた位置に置く。
    find(".time-schedule__order-summary").click
    expect(editor_titles.first(2)).to eq ["曲D（1回目）", "曲D（2回目）"]
    last_title = editor_titles.last
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", item(last_title).native)
    touch_drag(item("曲D（2回目）").find("[data-order-handle]"), rect(item(last_title).native)["bottom"] - 4)
    expect(editor_titles.last).to eq "曲D（2回目）"
    moved = editor_titles
    expect((moved.index("曲D（2回目）") - moved.index("曲D（1回目）")).abs).to be > 1
    click_button "この順番で再計算"
    expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順で再計算しました。")
    expect(slots.map(&:first)).to eq moved
    expect(slots.last).to eq ["曲D（2回目）", "ドラム2", "担当：Vo ボーカル1・ボーカル2（ツイン）／Ba ベース／Dr ドラム2"]
    expect(slots.find { |row| row[0] == "曲D（1回目）" }[1]).to eq "ドラム1"
    expect(download_rows).to eq preview_rows
    manual = slots

    # 時間の調整案を適用・取消しても、担当と出演順はそのまま。
    find(".time-schedule__adjust-button").click
    first(".time-schedule__plan-apply").click
    expect(page).to have_css(".time-schedule__adjust-applied")
    expect(slots).to eq manual
    expect(find("##{field('drums', 'mode')}").value).to eq "double"
    expect(download_rows).to eq preview_rows
    no_horizontal_scroll
    click_link "元の設定に戻す"
    expect(page).to have_no_css(".time-schedule__adjust-applied")
    expect(slots).to eq manual
    expect(download_rows).to eq preview_rows
  end

  # PC幅で、Gt 2枠・候補2人(長い名前)の曲の採用方法を切り替える。同じ回に出演はチェック欄、交代は「1回目／2回目」で
  # 見分けられ、名前が選択欄と重ならないこと。
  it "PC幅: Gt 2枠の曲は初期値で2人とも同じ回に出演し、交代・1人に戻すへ切り替えると欄が変わり、長い名前が重ならない" do
    # 名前の上限(20文字)いっぱい。
    long1 = "アレクサンドラ・ミヤモト・ローゼンバグ"
    long2 = "ベンジャミン・タカハシ・ヴァンデンベルグ"
    guitar_song = song("二本ギター曲", "Vocal" => ["ボーカル3"], "Guitar" => [[long1], [long2]], "Drums" => ["ドラム3"])
    visit public_event_time_schedule_path(event, schedule: base_params)
    expect(page).to have_css(".time-schedule__preview")
    use_desktop_viewport(width: 1280, height: 900)
    part_selector = "[data-member-song='#{guitar_song.id}'] [data-member-part='Guitar']"
    dom = "schedule_members_#{guitar_song.id}_guitar"
    find("#time-schedule-members summary").click unless find("#time-schedule-members")[:open]

    labels = -> { all("#{part_selector} .time-schedule__label").map(&:text) }
    expect(find("##{dom}_mode").value).to eq "together"
    expect(labels.call).to eq ["採用方法", "同じ回に出演する人（何人でも選べます）"]
    expect(find("##{dom}_pick_#{people[long1].id}")).to be_checked
    expect(find("##{dom}_pick_#{people[long2].id}")).to be_checked
    expect(find("#{part_selector} [data-member-together]").text).to eq "2人で1回演奏（ツイン）"

    no_overlap = lambda do
      boxes = page.evaluate_script(<<~JS, find(part_selector).native)
        (function (part) {
          var box = function (el) { var r = el.getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom]; };
          var shown = function (el) { return el.offsetParent !== null; };
          var fields = Array.prototype.filter.call(part.querySelectorAll('.time-schedule__field, .time-schedule__member-pick'), shown);
          var texts = Array.prototype.filter.call(part.querySelectorAll('.time-schedule__member-pick-name, .time-schedule__member-counts'), shown);
          return { legend: box(part.querySelector('legend')), part: box(part), fields: fields.map(box), texts: texts.map(box) };
        })(arguments[0])
      JS
      boxes["fields"].each do |field_box|
        expect(field_box[1]).to be >= boxes["legend"][3]
        expect(field_box[2]).to be <= boxes["part"][2] + 0.5
      end
      (boxes["fields"]).combination(2).each do |a, b|
        overlap = a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3]
        expect(overlap).to be false
      end
      boxes["texts"].each { |text_box| expect(text_box[2]).to be <= boxes["part"][2] + 0.5 }
    end
    no_overlap.call

    select "交代・2回演奏（各回1人ずつ）", from: "#{dom}_mode"
    expect(labels.call).to eq %w[採用方法 1回目 2回目]
    expect(page).to have_no_css("#{part_selector} [data-member-slot='picks']")
    no_overlap.call
    select long1, from: "#{dom}_first"
    select long2, from: "#{dom}_second"
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__table td", text: "二本ギター曲（2回目）")
    expect(slots.map(&:first)).to include("二本ギター曲（1回目）", "二本ギター曲（2回目）")
    expect(slots.find { |row| row[0] == "二本ギター曲（2回目）" }[2]).to eq "担当：Vo ボーカル3／Gt #{long2}／Dr ドラム3"
    expect(download_rows).to eq preview_rows

    # 同じ回に出演へ戻すとチェック欄は募集枠どおりの2人から始まるので、1人だけ外して1人に戻す。
    select "同じ回に出演（人数をチェックで選ぶ）", from: "#{dom}_mode"
    uncheck "#{dom}_pick_#{people[long1].id}"
    expect(find("#{part_selector} [data-member-together]").text).to eq "1人で演奏"
    no_overlap.call
    click_button "設定を変えて再計算"
    expect(page).to have_no_css(".time-schedule__table td", text: "二本ギター曲（2回目）")
    expect(slots.find { |row| row[0] == "二本ギター曲" }[2]).to eq "担当：Vo ボーカル3／Gt #{long2}／Dr ドラム3"
    expect(download_rows).to eq preview_rows
  end
end
