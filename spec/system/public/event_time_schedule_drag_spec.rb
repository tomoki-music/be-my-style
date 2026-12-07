require "rails_helper"
require "net/http"
require "zip"

# 「出演順を編集」のハンドルをマウス(PC幅)・タッチ(375px)で実際につかんで動かし、ドロップした順番が
# 再計算・調整案の適用と取消・Excelまで引き継がれること。ボタン操作だけの確認は event_time_schedule_order_spec.rb、
# 計算とExcelの中身の詳細は request spec / service spec。
RSpec.describe "タイムスケジュールの出演順のドラッグ", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "ドラッグライブ",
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
  # 休憩0回・転換10分。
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
    visit new_customer_session_path
    fill_in "customer_email", with: owner.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  # 途中で失敗しても指・ボタンが押されたままにならないよう離してから、タッチの再現を戻す。
  after do
    browser = page.driver.browser
    browser.execute_cdp("Input.dispatchTouchEvent", type: "touchCancel", touchPoints: [])
    browser.execute_cdp("Input.dispatchMouseEvent", type: "mouseReleased", x: 0, y: 0, button: "left", buttons: 0, clickCount: 1)
    browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
  rescue Selenium::WebDriver::Error::WebDriverError
    nil
  end

  def visit_schedule(params)
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__preview")
  end

  def editor_titles
    all(".time-schedule__order-item .time-schedule__order-title").map(&:text)
  end

  def dom_tokens
    all(".time-schedule__order-item").map { |item| item["data-token"] }.join(",")
  end

  def apply_value
    find(".time-schedule__order-apply").value
  end

  def summary
    all(".time-schedule__summary-item").to_h { |item| [item.find("dt").text.strip, item.find("dd").text.strip] }
  end

  def table_slots
    all(".time-schedule__row--band td:nth-child(6), .time-schedule__row--session td:nth-child(6)").map { |td| td.text.lines.first.strip }
  end

  def changeover_count
    all(".time-schedule__row--changeover").size
  end

  def item(title)
    find(:xpath, "//li[contains(@class, 'time-schedule__order-item')][.//span[contains(@class, 'time-schedule__order-title')][normalize-space(.)='#{title}']]")
  end

  # ビューポート基準の矩形(CSS px)。
  def rect(selector_or_element)
    element = selector_or_element.is_a?(String) ? find(selector_or_element) : selector_or_element
    page.evaluate_script("(function (el) { var r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, top: r.top, bottom: r.bottom }; })(arguments[0])", element)
  end

  def handle_of(title)
    item(title).find("[data-order-handle]")
  end

  def scroll_into_middle(element)
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", element)
  end

  # --- マウス(CDP の Input.dispatchMouseEvent。実際のマウス入力と同じ経路で pointer イベントになる) ---
  def mouse(type, x, y, buttons:)
    page.driver.browser.execute_cdp("Input.dispatchMouseEvent", type: type, x: x.round, y: y.round, button: "left",
                                                                buttons: buttons, clickCount: type == "mouseMoved" ? 0 : 1)
  end

  def mouse_drag(handle, to_y:, steps: 8)
    from = rect(handle)
    mouse("mouseMoved", from["x"], from["y"], buttons: 0)
    mouse("mousePressed", from["x"], from["y"], buttons: 1)
    dy = (to_y - from["y"]) / steps.to_f
    steps.times do |i|
      mouse("mouseMoved", from["x"], from["y"] + dy * (i + 1), buttons: 1)
      sleep 0.02
    end
    yield if block_given? # 離す前の表示を確かめる
    mouse("mouseReleased", from["x"], to_y, buttons: 0)
  end

  # --- タッチ(CDP の Input.dispatchTouchEvent。指の操作と同じ入力経路で、touch-action も効く) ---
  def enable_touch
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
  end

  def touch(type, x, y)
    points = type == "touchEnd" || type == "touchCancel" ? [] : [{ x: x.round, y: y.round }]
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: type, touchPoints: points)
  end

  def touch_move_path(from_x, from_y, to_y, steps: 10)
    dy = (to_y - from_y) / steps.to_f
    steps.times do |i|
      touch("touchMove", from_x, from_y + dy * (i + 1))
      sleep 0.02 # requestAnimationFrame を回すため
    end
  end

  # 進行表のHTMLと、同じ画面のExcelダウンロードを行単位で比べる。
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

  it "PC幅: マウスで曲1をバンドAの下へドロップ→ボタンでも食い違わず、再計算で転換2→3回・終了10分遅れ、調整案の適用と取消・Excelも同じ順番" do
    visit_schedule(base_params.merge(order: grouped))
    use_desktop_viewport
    expect(editor_titles).to eq ["🎸 バンドA", "🎸 バンドB", "曲1", "曲2"]
    expect(changeover_count).to eq 2
    expect(summary["終了予定"]).to eq "19:06"

    scroll_into_middle(item("曲1").native)
    target = rect(item("🎸 バンドB"))
    mouse_drag(handle_of("曲1"), to_y: target["top"] + 4) do
      expect(page).to have_css(".time-schedule__order-placeholder", text: "ここに入る（2番目）")
    end
    expect(page).to have_no_css(".time-schedule__order-placeholder")
    expect(editor_titles).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    expect(apply_value).to eq mixed
    expect(dom_tokens).to eq apply_value
    expect(item("曲1").find(".time-schedule__order-number").text).to eq "2"
    within(item("曲1")) { expect(find("[data-order-jump]").value).to eq "2" }
    expect(page).to have_css("[data-order-status]", text: "曲1を2番目に移動しました", visible: :all)

    # ドラッグの後に既存のボタン・選択で動かしても、画面と送信値が一致したまま。
    within(item("曲2")) { click_button "上へ" }
    expect(editor_titles).to eq ["🎸 バンドA", "曲1", "曲2", "🎸 バンドB"]
    expect(dom_tokens).to eq apply_value
    within(item("曲2")) { find("[data-order-jump]").select("4番目へ") }
    expect(editor_titles).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    expect(apply_value).to eq mixed

    click_button "この順番で再計算"
    expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順で再計算しました。")
    expect(editor_titles).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    expect(table_slots).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    expect(changeover_count).to eq 3
    expect(summary["終了予定"]).to eq "19:16"
    expect(summary["内訳"]).to include("転換3回×10分")
    expect(find("#schedule_order", visible: :all).value).to eq mixed
    expect(download_rows).to eq preview_rows

    # 終了を19:00にすると16分超過。転換を短くする調整案を適用→取消しても手動順のまま。
    fill_in "schedule_end_time", with: "19:00"
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__summary-item", text: "16分超過")
    expect(table_slots).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    find(".time-schedule__adjust-button").click
    within(first(".time-schedule__plan", text: "転換：1回10分 → 5分（3回", minimum: 1)) { find(".time-schedule__plan-apply").click }
    expect(page).to have_css(".time-schedule__adjust-applied")
    expect(table_slots).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    expect(changeover_count).to eq 3
    expect(summary["内訳"]).to include("転換3回×5分")
    expect(download_rows).to eq preview_rows
    click_link "元の設定に戻す"
    expect(page).to have_no_css(".time-schedule__adjust-applied")
    expect(page).to have_css(".time-schedule__summary-item", text: "16分超過")
    expect(editor_titles).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    expect(download_rows).to eq preview_rows
  end

  # 曲1をマウスでバンドBの上へ運んで「バンドA → 曲1 → バンドB → 曲2」にし、転換を5分にして指定のボタンで再計算する。
  def drag_song1_and_recalc_with(button)
    visit_schedule(base_params.merge(order: grouped))
    use_desktop_viewport
    scroll_into_middle(item("曲1").native)
    mouse_drag(handle_of("曲1"), to_y: rect(item("🎸 バンドB"))["top"] + 4)
    expect(editor_titles).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
    expect(find("#schedule_order", visible: :all).value).to eq mixed
    fill_in "schedule_changeover_minutes", with: 5
    click_button button
    expect(page).to have_css(".time-schedule__summary-item", text: "転換3回×5分")
    [table_slots, changeover_count, summary, find("#schedule_order", visible: :all).value, download_rows == preview_rows]
  end

  it "ドラッグ後に転換を10分→5分にすると、「設定を変えて再計算」でも「この順番で再計算」でも混在順のまま転換3回・終了19:01になり、Excelも一致する" do
    by_settings = drag_song1_and_recalc_with("設定を変えて再計算")
    by_order = drag_song1_and_recalc_with("この順番で再計算")

    [by_settings, by_order].each do |slots, changeovers, values, order, excel_matches|
      expect(slots).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
      expect(changeovers).to eq 3
      expect(values["終了予定"]).to eq "19:01" # 転換10分の19:16から15分短縮
      expect(values["出演順"]).to eq "主催者が指定した順番"
      expect(order).to eq mixed
      expect(excel_matches).to be true
    end
    expect(by_order).to eq by_settings
  end

  it "「上へ」「○番目へ」の編集も「設定を変えて再計算」に反映され、編集していない・表示時の順番に戻したときはおまかせ順のまま" do
    visit_schedule(base_params)
    use_desktop_viewport
    find(".time-schedule__order-summary").click
    expect(page).to have_css(".time-schedule__order-item", count: 4)
    auto_order = editor_titles
    expect(page).to have_no_css("#schedule_order", visible: :all)

    # 動かしてから元に戻すと、おまかせ順のまま(schedule[order] を送らない)。
    within(item(auto_order.last)) { click_button "上へ" }
    expect(page).to have_css("#schedule_order", visible: :all)
    within(item(auto_order.last)) { click_button "下へ" }
    expect(page).to have_no_css("#schedule_order", visible: :all)
    fill_in "schedule_changeover_minutes", with: 5
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__summary-item", text: /転換\d+回×5分/)
    expect(summary).not_to have_key("出演順")
    expect(find(".time-schedule__order-mode").text).to start_with("おまかせ順")
    expect(page).to have_no_css("#schedule_order", visible: :all)
    find(".time-schedule__order-summary").click
    expect(editor_titles).to eq auto_order

    # ボタンで並べ替えて、上の設定と一緒に「設定を変えて再計算」。
    within(item(auto_order.last)) { find("[data-order-jump]").select("1番目へ") }
    within(item(auto_order.first)) { click_button "下へ" }
    edited = editor_titles
    expect(edited).not_to eq auto_order
    expect(find("#schedule_order", visible: :all).value).to eq apply_value
    fill_in "schedule_changeover_minutes", with: 10
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__summary-item", text: /転換\d+回×10分/)
    expect(table_slots).to eq edited
    expect(summary["出演順"]).to eq "主催者が指定した順番"
    expect(download_rows).to eq preview_rows
  end

  context "375px幅のタッチ" do
    before do
      visit_schedule(base_params.merge(order: grouped))
      use_mobile_viewport(width: 375, height: 812)
      enable_touch
      expect(page.evaluate_script("window.innerWidth")).to eq 375
    end

    it "ハンドルを指でつかんで動かすと挿入位置が出て、離すと順番に反映される。再計算で転換2→3回・終了10分遅れ" do
      scroll_into_middle(item("🎸 バンドB").native)
      from = rect(handle_of("曲1"))
      target = rect(item("🎸 バンドB"))
      touch("touchStart", from["x"], from["y"])
      touch_move_path(from["x"], from["y"], target["top"] + 4)
      expect(page).to have_css(".time-schedule__order-item--dragging", text: "曲1")
      expect(page).to have_css(".time-schedule__order-placeholder", text: "ここに入る（2番目）")
      touch("touchEnd", 0, 0)

      expect(page).to have_no_css(".time-schedule__order-placeholder")
      expect(editor_titles).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
      expect(apply_value).to eq mixed
      within(item("曲2")) { click_button "上へ" }
      within(item("曲2")) { click_button "下へ" }
      expect(dom_tokens).to eq mixed
      expect(apply_value).to eq mixed
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375

      click_button "この順番で再計算"
      expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順で再計算しました。")
      expect(table_slots).to eq ["🎸 バンドA", "曲1", "🎸 バンドB", "曲2"]
      expect(changeover_count).to eq 3
      expect(summary["終了予定"]).to eq "19:16"
      expect(download_rows).to eq preview_rows
    end

    it "曲名部分を指でなぞると通常の縦スクロールになり、ドラッグは始まらない" do
      page.execute_script("window.scrollTo(0, 0)")
      scroll_into_middle(item("曲1").native)
      before_scroll = page.evaluate_script("window.pageYOffset")
      title = rect(item("曲1").find(".time-schedule__order-title"))
      touch("touchStart", title["x"], title["y"])
      touch_move_path(title["x"], title["y"], title["y"] + 200)
      expect(page).to have_no_css(".time-schedule__order-placeholder")
      touch("touchEnd", 0, 0)
      expect(page.evaluate_script("window.pageYOffset")).to be < before_scroll
      expect(editor_titles).to eq ["🎸 バンドA", "🎸 バンドB", "曲1", "曲2"]
      expect(apply_value).to eq grouped
    end

    it "途中でキャンセルされたら、ドラッグ開始前の順番のまま" do
      scroll_into_middle(item("🎸 バンドB").native)
      from = rect(handle_of("曲2"))
      touch("touchStart", from["x"], from["y"])
      touch_move_path(from["x"], from["y"], rect(item("🎸 バンドA"))["top"] + 4)
      expect(page).to have_css(".time-schedule__order-placeholder", text: "ここに入る（1番目）")
      touch("touchCancel", 0, 0)
      expect(page).to have_no_css(".time-schedule__order-placeholder")
      expect(page).to have_no_css(".time-schedule__order-item--dragging")
      expect(editor_titles).to eq ["🎸 バンドA", "🎸 バンドB", "曲1", "曲2"]
      expect(apply_value).to eq grouped
    end
  end

  it "長い一覧では、画面の上端に近づけると自動でスクロールし、画面外だった先頭へ移動できる(375pxタッチ)" do
    extra = (3..14).map { |n| session_song("曲#{n}") }
    visit_schedule(base_params.merge(end_time: "23:59"))
    use_mobile_viewport(width: 375, height: 812)
    enable_touch
    find(".time-schedule__order-summary").click
    last_title = editor_titles.last
    first_title = editor_titles.first
    expect(editor_titles.size).to eq 4 + extra.size

    scroll_into_middle(item(last_title).native)
    expect(rect(item(first_title))["bottom"]).to be < 0 # 先頭は画面外
    from = rect(handle_of(last_title))
    touch("touchStart", from["x"], from["y"])
    touch_move_path(from["x"], from["y"], 8)
    # 指を上端に置いたまま、先頭が見えるまで自動スクロールを待つ。
    Timeout.timeout(10) do
      loop do
        touch("touchMove", from["x"], 8)
        break if page.evaluate_script("window.pageYOffset").zero? || rect(item(first_title))["top"] > 60

        sleep 0.05
      end
    end
    first = rect(item(first_title))
    touch_move_path(from["x"], 8, first["top"] + 4, steps: 4)
    expect(page).to have_css(".time-schedule__order-placeholder", text: "ここに入る（1番目）")
    touch("touchEnd", 0, 0)

    expect(editor_titles.first).to eq last_title
    expect(editor_titles.second).to eq first_title
    expect(dom_tokens).to eq apply_value
  end
end
