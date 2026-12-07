require "rails_helper"
require "net/http"
require "zip"

# 手で置いた休憩は直前の出演枠についていく。出演枠を「上へ」「下へ」「○番目へ」・ドラッグ・「出演順をおまかせに戻す」の
# どれで動かしても、その枠のすぐ後に残り、ほかの出演枠が間に入らない。編集一覧・プレビュー・ダウンロードした .xlsx で同じ位置になる。
RSpec.describe "タイムスケジュールの手で置いた休憩が出演枠についていく", type: :system, js: true do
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
  # A・B・C・D はドラムが別々の人(要確認が出ない)。休憩10分×1回を B の後に手で置いた状態から始める。
  let!(:a) { session_song("曲A", "Drums" => ["ドラムA"]) }
  let!(:b) { session_song("曲B", "Drums" => ["ドラムB"]) }
  let!(:c) { session_song("曲C", "Drums" => ["ドラムC"]) }
  let!(:d) { session_song("曲D", "Drums" => ["ドラムD"]) }
  let(:break_title) { "休憩①（10分）" }
  let(:base_params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "30", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "1", cleanup_minutes: "15",
      order: [a, b, c, d].map { |song| token(song) }.join(","), breaks: token(b) }
  end

  def session_song(name, parts)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    { "Vocal" => ["ボーカル"] }.merge(parts).each do |part, names|
      join_part = FactoryBot.create(:join_part, song: song, join_part_name: part)
      names.each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
    end
    song
  end

  def token(song, round = nil)
    round ? "s#{song.id}-#{round}" : "s#{song.id}"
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
    page.driver.browser.execute_cdp("Input.dispatchMouseEvent", type: "mouseReleased", x: 0, y: 0, button: "left", buttons: 0, clickCount: 1)
  rescue Selenium::WebDriver::Error::WebDriverError
    nil
  end

  def visit_schedule(params)
    visit public_event_time_schedule_path(event, schedule: params)
    use_desktop_viewport
    expect(page).to have_css(".time-schedule__preview")
    find("#time-schedule-order summary").click unless find("#time-schedule-order")[:open]
  end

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

  # 進行表(プレビュー・Excel)の出演枠と休憩の並び。準備・片付け・転換は除き、休憩は「休憩」。
  def schedule_outline(rows)
    rows.filter_map do |cells|
      case cells[4]
      when "休憩" then "休憩"
      when "セッション" then cells[5].lines.first.strip
      end
    end
  end

  def rect(element)
    page.evaluate_script("(function (el) { var r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, top: r.top }; })(arguments[0])", element)
  end

  def mouse(type, x, y, buttons:)
    page.driver.browser.execute_cdp("Input.dispatchMouseEvent", type: type, x: x.round, y: y.round, button: "left",
                                                                buttons: buttons, clickCount: type == "mouseMoved" ? 0 : 1)
  end

  # row のハンドルをつかんで、to の行の上端近く(to の直前)まで運んで離す。
  def mouse_drag(row, to:)
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", row.native)
    from = rect(row.find("[data-order-handle]").native)
    to_y = rect(to.native)["top"] + 4
    mouse("mouseMoved", from["x"], from["y"], buttons: 0)
    mouse("mousePressed", from["x"], from["y"], buttons: 1)
    8.times do |i|
      mouse("mouseMoved", from["x"], from["y"] + (to_y - from["y"]) * (i + 1) / 8.0, buttons: 1)
      sleep 0.02
    end
    mouse("mouseReleased", from["x"], to_y, buttons: 0)
  end

  # ボタンで送り、次のページが表示されるまで待つ(「設定を変えて再計算」は完了の案内を出さないため)。
  def submit(label)
    page.execute_script("document.querySelector('.time-schedule__preview').setAttribute('data-before-submit', '1')")
    click_button label
    expect(page).to have_no_css("[data-before-submit]", wait: 10)
    expect(page).to have_css(".time-schedule__preview")
  end

  # 編集一覧・プレビュー・ダウンロードした .xlsx の出演枠と休憩の並びがすべて expected。
  def expect_everywhere(expected)
    expect(editor_rows).to eq expected.map { |title| title == "休憩" ? break_title : title }
    expect(schedule_outline(preview_rows)).to eq expected
    downloaded = download_rows
    expect(schedule_outline(downloaded)).to eq expected
    expect(downloaded).to eq preview_rows
  end

  describe "A → B → 休憩 → C → D から B を C の後へ動かすと A → C → B → 休憩 → D" do
    let(:moved) { %w[曲A 曲C 曲B 休憩 曲D] }

    [["「下へ」", "この順番で再計算"], ["「下へ」", "設定を変えて再計算"],
     ["ドラッグ", "この順番で再計算"], ["ドラッグ", "設定を変えて再計算"]].each do |operation, button|
      it "#{operation}で動かし「#{button}」を押すと、編集一覧・プレビュー・Excelで休憩は B の直後" do
        visit_schedule(base_params)
        expect_everywhere(%w[曲A 曲B 休憩 曲C 曲D])

        if operation == "ドラッグ"
          mouse_drag(item("曲B"), to: item("曲D"))
        else
          within(item("曲B")) { click_button "下へ" }
        end
        expect(editor_rows).to eq ["曲A", "曲C", "曲B", break_title, "曲D"]
        expect(breaks_value).to eq token(b)
        expect(find("#schedule_order", visible: :all).value).to eq [a, c, b, d].map { |song| token(song) }.join(",")

        submit(button)
        expect_everywhere(moved)
        expect(summary.values_at("出演順", "休憩の位置")).to eq %w[主催者が指定した順番 主催者が指定した位置]
      end
    end
  end

  it "ほかの出演枠を「○番目へ」・ドラッグ・「上へ」で動かしても、B と休憩の間には入らない" do
    visit_schedule(base_params)

    within(item("曲D")) { find("[data-order-jump]").select("3番目へ") }
    expect(editor_rows).to eq ["曲A", "曲B", break_title, "曲D", "曲C"]
    # B と休憩の間(休憩の行の直前)に C を落としても、C は3番目に入り、休憩は B の直後のまま。
    mouse_drag(item("曲C"), to: break_item)
    expect(editor_rows).to eq ["曲A", "曲B", break_title, "曲C", "曲D"]
    within(item("曲B")) { click_button "上へ" }
    expect(editor_rows).to eq ["曲B", break_title, "曲A", "曲C", "曲D"]
    expect(breaks_value).to eq token(b)

    submit("この順番で再計算")
    expect_everywhere(%w[曲B 休憩 曲A 曲C 曲D])
  end

  it "「出演順をおまかせに戻す」でも休憩は B の直後に残り、「休憩をおまかせ位置に戻す」で手動の指定が外れる(出演順はそのまま)" do
    visit_schedule(base_params.merge(order: [b, d, c, a].map { |song| token(song) }.join(",")))
    expect(editor_rows).to eq ["曲B", break_title, "曲D", "曲C", "曲A"]

    submit("出演順をおまかせに戻す")
    expect(page).to have_css(".time-schedule__order-notice", text: "おまかせ順")
    expect(summary).not_to have_key("出演順")
    expect(summary["休憩の位置"]).to eq "主催者が指定した位置"
    titles = editor_rows
    expect(titles.index(break_title)).to eq titles.index("曲B") + 1
    expect_everywhere(titles.map { |title| title == break_title ? "休憩" : title })

    within(item("曲B")) { click_button "上へ" } unless titles.first == "曲B"
    reordered = editor_rows.reject { |title| title == break_title }
    submit("この順番で再計算")
    submit("休憩をおまかせ位置に戻す")
    expect(page).to have_css(".time-schedule__order-notice", text: "休憩をおまかせ位置に戻して再計算しました（出演順はそのままです）。")
    expect(summary).not_to have_key("休憩の位置")
    expect(editor_rows.reject { |title| title == break_title }).to eq reordered
    expect(break_item["data-break-manual"]).to eq "0"
    expect(breaks_value).to be_nil
    expect(download_rows).to eq preview_rows
  end

  it "休憩を C の後へ動かすと C が新しい基準になり、C を動かすと一緒に動く" do
    visit_schedule(base_params)

    within(break_item) { find("[data-break-jump]").select("3番目の後へ（曲C）") }
    expect(editor_rows).to eq ["曲A", "曲B", "曲C", break_title, "曲D"]
    within(item("曲C")) { click_button "上へ" }
    within(item("曲C")) { click_button "上へ" }
    expect(editor_rows).to eq ["曲C", break_title, "曲A", "曲B", "曲D"]
    expect(breaks_value).to eq token(c)

    submit("この順番で再計算")
    expect_everywhere(%w[曲C 休憩 曲A 曲B 曲D])
  end

  context "2回演奏する曲" do
    let!(:e) { session_song("曲E", "Drums" => %w[ドラムE1 ドラムE2]) }
    let(:members) do
      { e.id.to_s => { "Drums" => { "mode" => "double", "first" => people["ドラムE1"].id.to_s, "second" => people["ドラムE2"].id.to_s } } }
    end

    it "1回目と2回目は別の出演枠。1回目の後に置いた休憩は1回目についていき、2回目を動かしても動かない" do
      order = [token(e, 1), token(a), token(e, 2), token(b), token(c), token(d)].join(",")
      visit_schedule(base_params.merge(members: members, order: order, breaks: token(e, 1)))
      expect(editor_rows).to eq ["曲E（1回目）", break_title, "曲A", "曲E（2回目）", "曲B", "曲C", "曲D"]

      within(item("曲E（2回目）")) { find("[data-order-jump]").select("2番目へ") }
      expect(editor_rows).to eq ["曲E（1回目）", break_title, "曲E（2回目）", "曲A", "曲B", "曲C", "曲D"]
      within(item("曲E（1回目）")) { find("[data-order-jump]").select("4番目へ") }
      expect(editor_rows).to eq ["曲E（2回目）", "曲A", "曲B", "曲E（1回目）", break_title, "曲C", "曲D"]
      expect(breaks_value).to eq token(e, 1)

      submit("設定を変えて再計算")
      expect_everywhere(["曲E（2回目）", "曲A", "曲B", "曲E（1回目）", "休憩", "曲C", "曲D"])
    end
  end
end
