require "rails_helper"
require "net/http"
require "zip"

# 「出演順を編集」の休憩の行を、375px のタッチと PC 幅のマウス・ボタン・位置選択で動かし、再計算・Excel に反映されること。
# 計算の詳細は spec/services/events/time_schedule_break_positions_spec.rb、Excel の中身は request spec。
RSpec.describe "タイムスケジュールの休憩の位置の編集", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "休憩ライブ",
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
  let!(:songs) { (1..6).map { |number| session_song("D曲#{number}", "ドラムD") } }
  let!(:other) { session_song("別ドラム曲", "ドラムE") }
  # 休憩10分×1回・セッション8分。出演順は D曲1〜6 → 別ドラム曲 に固定して、休憩だけを動かす。
  let(:base_params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "30", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "1", cleanup_minutes: "15",
      order: [*songs, other].map { |song| "s#{song.id}" }.join(",") }
  end

  def session_song(name, drum)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    { "Vocal" => "ボーカル", "Guitar" => "ギター", "Drums" => drum }.each do |part, person|
      JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
    end
    song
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

  def visit_schedule(params)
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__preview")
  end

  # 一覧の並び(休憩の行は「休憩①（10分）」)。
  def editor_rows
    all(".time-schedule__order-list > li").map { |li| li.find(".time-schedule__order-title").text }
  end

  def break_item
    find(".time-schedule__order-item--break")
  end

  def item(title)
    find(:xpath, "//li[@data-order-row='slot'][.//span[contains(@class, 'time-schedule__order-title')][normalize-space(.)='#{title}']]")
  end

  def breaks_value
    page.has_css?("#schedule_breaks", visible: :all, wait: 0) ? find("#schedule_breaks", visible: :all).value : nil
  end

  def summary
    all(".time-schedule__summary-item").to_h { |entry| [entry.find("dt").text.strip, entry.find("dd").text.strip] }
  end

  # 進行表の [区分, 内容の1行目]
  def table_outline
    all(".time-schedule__table tbody tr").map do |tr|
      cells = tr.all("td", visible: :all)
      [cells[4].text, cells[5].text.lines.first.to_s.strip]
    end
  end

  def rect(element)
    page.evaluate_script("(function (el) { var r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, top: r.top, bottom: r.bottom }; })(arguments[0])", element)
  end

  def scroll_into_middle(element)
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", element)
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

  def mouse(type, x, y, buttons:)
    page.driver.browser.execute_cdp("Input.dispatchMouseEvent", type: type, x: x.round, y: y.round, button: "left",
                                                                buttons: buttons, clickCount: type == "mouseMoved" ? 0 : 1)
  end

  # row のハンドルをつかんで、to の行の上端近く(to の直前)まで運んで離す。
  def mouse_drag(row, to:)
    scroll_into_middle(row.native)
    from = rect(row.find("[data-order-handle]").native)
    to_y = rect(to.native)["top"] + 4
    mouse("mouseMoved", from["x"], from["y"], buttons: 0)
    mouse("mousePressed", from["x"], from["y"], buttons: 1)
    8.times do |i|
      mouse("mouseMoved", from["x"], from["y"] + (to_y - from["y"]) * (i + 1) / 8.0, buttons: 1)
      sleep 0.02
    end
    yield if block_given?
    mouse("mouseReleased", from["x"], to_y, buttons: 0)
  end

  def touch(type, x, y)
    points = type == "touchEnd" || type == "touchCancel" ? [] : [{ x: x.round, y: y.round }]
    page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: type, touchPoints: points)
  end

  def touch_move_path(from_x, from_y, to_y, steps: 10)
    dy = (to_y - from_y) / steps.to_f
    steps.times do |i|
      touch("touchMove", from_x, from_y + dy * (i + 1))
      sleep 0.02
    end
  end

  let(:initial_rows) { ["D曲1", "D曲2", "D曲3", "D曲4", "D曲5", "休憩①（10分）", "D曲6", "別ドラム曲"] }

  context "375px幅のタッチ" do
    before do
      visit_schedule(base_params)
      use_mobile_viewport(width: 375, height: 812)
      page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)
      expect(page.evaluate_script("window.innerWidth")).to eq 375
    end

    it "休憩の行のハンドルを指で2曲目の後へ動かして再計算すると、休憩は2曲目の後・警告なし・終了予定は同じ。置けない位置では離しても動かない" do
      expect(editor_rows).to eq initial_rows
      expect(summary["終了予定"]).to eq "18:36"
      expect(breaks_value).to be_nil
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
      # スマホ幅では担当の列を隠し、内容欄の下に担当を出す。
      expect(page).to have_no_css(".time-schedule__table td[data-part='Vo']")
      expect(first(".time-schedule__row--session [data-cell-members]")).to have_text("Vo ボーカル")

      scroll_into_middle(item("D曲3").native)
      from = rect(break_item.find("[data-order-handle]").native)
      touch("touchStart", from["x"], from["y"])
      touch_move_path(from["x"], from["y"], rect(item("D曲3").native)["top"] + 4)
      expect(page).to have_css(".time-schedule__order-item--dragging", text: "休憩①")
      expect(page).to have_css(".time-schedule__order-placeholder", text: "ここに入る（2番目の後（D曲2））")
      touch("touchEnd", 0, 0)

      expect(page).to have_no_css(".time-schedule__order-placeholder")
      expect(editor_rows).to eq ["D曲1", "D曲2", "休憩①（10分）", "D曲3", "D曲4", "D曲5", "D曲6", "別ドラム曲"]
      expect(breaks_value).to eq "s#{songs[1].id}"
      expect(break_item).to have_text("主催者が指定した位置")

      # 先頭(D曲1の前)へ運ぶと「ここには置けません」。離しても元の位置のまま。
      scroll_into_middle(item("D曲1").native)
      from = rect(break_item.find("[data-order-handle]").native)
      touch("touchStart", from["x"], from["y"])
      touch_move_path(from["x"], from["y"], rect(item("D曲1").native)["top"] + 2)
      expect(page).to have_css(".time-schedule__order-placeholder", text: "ここには置けません")
      touch("touchEnd", 0, 0)
      expect(editor_rows).to eq ["D曲1", "D曲2", "休憩①（10分）", "D曲3", "D曲4", "D曲5", "D曲6", "別ドラム曲"]
      expect(page).to have_css("[data-order-status]", text: "休憩は出演枠と出演枠の間にだけ置けます。", visible: :all)

      click_button "この順番で再計算"
      expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順・休憩の位置で再計算しました。")
      expect(table_outline.map(&:last)).to eq %w[準備・リハーサル D曲1 D曲2 休憩 D曲3 D曲4 D曲5 D曲6 別ドラム曲 片付け]
      expect(page).to have_no_css(".time-schedule__row--notice")
      expect(summary.values_at("終了予定", "休憩の位置")).to eq ["18:36", "主催者が指定した位置"]
      expect(editor_rows).to eq ["D曲1", "D曲2", "休憩①（10分）", "D曲3", "D曲4", "D曲5", "D曲6", "別ドラム曲"]
      expect(download_rows).to eq preview_rows
      expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
    end
  end

  context "PC幅" do
    before do
      visit_schedule(base_params)
      use_desktop_viewport
    end

    it "休憩の「上へ」「下へ」・位置選択で動かし、6曲すべてを休憩より前にすると6曲目の前に要確認。手で置いた休憩は出演枠のボタン操作で直前の枠についていく" do
      expect(page).to have_css(".time-schedule__table td[data-part='Vo']", text: "ボーカル")
      within(break_item) { click_button "上へ" }
      expect(editor_rows).to eq ["D曲1", "D曲2", "D曲3", "D曲4", "休憩①（10分）", "D曲5", "D曲6", "別ドラム曲"]
      within(break_item) { click_button "下へ" }
      within(break_item) { click_button "下へ" }
      expect(editor_rows).to eq ["D曲1", "D曲2", "D曲3", "D曲4", "D曲5", "D曲6", "休憩①（10分）", "別ドラム曲"]
      within(break_item) { expect(find("[data-order-move='down']")).to be_disabled }
      expect(breaks_value).to eq "s#{songs[5].id}"

      # 別ドラム曲を「上へ」で動かしても、休憩は D曲6 についていき、間に割り込まない。D曲6 が最後になると置けない位置として知らせる。
      within(item("別ドラム曲")) { click_button "上へ" }
      expect(editor_rows).to eq ["D曲1", "D曲2", "D曲3", "D曲4", "D曲5", "別ドラム曲", "D曲6", "休憩①（10分）"]
      expect(break_item).to have_css("[data-break-invalid]", text: "最後の出演枠の後には置けません")
      within(item("別ドラム曲")) { click_button "下へ" }
      expect(editor_rows).to eq ["D曲1", "D曲2", "D曲3", "D曲4", "D曲5", "D曲6", "休憩①（10分）", "別ドラム曲"]
      expect(page).to have_no_css("[data-break-warning]", visible: true)
      expect(find("#schedule_order", visible: :all).value).to eq base_params[:order]

      click_button "この順番で再計算"
      expect(page).to have_css(".time-schedule__row--notice")
      expect(table_outline.map(&:first)).to eq %w[準備 セッション セッション セッション セッション セッション 要確認 セッション 休憩 セッション 片付け]
      expect(table_outline[7].last).to eq "D曲6"
      expect(summary["終了予定"]).to eq "18:36"
      expect(item("D曲6")).to have_css(".time-schedule__order-warning", text: "要確認")
      expect(download_rows).to eq preview_rows

      # 位置選択で5曲目の後へ戻すと警告は消える。
      within(break_item) { find("[data-break-jump]").select("5番目の後へ（D曲5）") }
      expect(breaks_value).to eq "s#{songs[4].id}"
      click_button "設定を変えて再計算"
      expect(page).to have_no_css(".time-schedule__row--notice")
      expect(summary["終了予定"]).to eq "18:36"
      expect(download_rows).to eq preview_rows
    end

    it "マウスでも休憩を動かせ、「休憩をおまかせ位置に戻す」で出演順を保ったまま休憩だけ戻る。出演枠の移動で置けない位置になった休憩は知らせる" do
      mouse_drag(break_item, to: item("D曲3")) do
        expect(page).to have_css(".time-schedule__order-placeholder", text: "2番目の後（D曲2）")
      end
      expect(editor_rows).to eq ["D曲1", "D曲2", "休憩①（10分）", "D曲3", "D曲4", "D曲5", "D曲6", "別ドラム曲"]

      # 出演枠をマウスで運んでも、休憩は直前の D曲2 についていく。
      mouse_drag(item("D曲1"), to: item("D曲3"))
      expect(editor_rows).to eq ["D曲2", "休憩①（10分）", "D曲1", "D曲3", "D曲4", "D曲5", "D曲6", "別ドラム曲"]
      # D曲2 を最後にすると休憩も最後の後になり、置けない位置にあることを知らせる(送るとおまかせ位置に置き直す)。
      within(item("D曲2")) { find("[data-order-jump]").select("7番目へ") }
      expect(editor_rows).to eq ["D曲1", "D曲3", "D曲4", "D曲5", "D曲6", "別ドラム曲", "D曲2", "休憩①（10分）"]
      expect(break_item).to have_css("[data-break-invalid]", text: "最後の出演枠の後には置けません")
      expect(page).to have_css("[data-break-warning]", text: "置けない位置にある休憩が1件あります")
      expect(breaks_value).to eq "s#{songs[1].id}"

      reordered = editor_rows.reject { |title| title.start_with?("休憩") }
      click_button "休憩をおまかせ位置に戻す"
      expect(page).to have_css(".time-schedule__order-notice", text: "休憩をおまかせ位置に戻して再計算しました（出演順はそのままです）。")
      expect(summary).not_to have_key("休憩の位置")
      expect(summary["出演順"]).to eq "主催者が指定した順番"
      expect(editor_rows.reject { |title| title.start_with?("休憩") }).to eq reordered
      expect(breaks_value).to be_nil
      expect(download_rows).to eq preview_rows
    end
  end
end
