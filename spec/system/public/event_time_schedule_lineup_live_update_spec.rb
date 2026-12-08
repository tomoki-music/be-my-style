require "rails_helper"
require "net/http"
require "zip"

# 「出演順・メンバー」一覧を編集のたびに描き直す処理(time_schedule_lineup.js)の、応答の順番・失敗に関わる所。
# 描き直しの通信(fetch)をブラウザ内で止めておき、届く順番と成否をテストから決める。
# - 候補の変更 → 曲順の移動と続けて操作し、先に送った分の応答が後から届いても、最後の選択・出演順・手動の休憩・予定時刻が残る。
# - 応答を待っている間に「この内容で再計算」を押しても、最新の入力で再計算する。
# - 描き直せなかったときは選択を残し、古い時刻を予定・確定として見せず、そのまま再計算できる。
# - 各回1人のパート(ラジオ)で人を替えると、外した人・選んだ人の出演曲数が別の曲の候補欄でも再計算前に変わる。
RSpec.describe "タイムスケジュールの「出演順・メンバー」の描き直し(応答の順番・失敗)", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "描き直しライブ",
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
  # ドラム1 は「ほかの曲」の Dr 候補にもいる(別の曲の候補欄の出演曲数を見る)。
  let!(:target) { song("ギター2本曲", "Vocal" => %w[ボーカル1], "Guitar" => %w[ギター1 ギター2], "Bass" => %w[ベース], "Drums" => %w[ドラム1 ドラム2]) }
  let!(:plain) { song("ふつうの曲", "Vocal" => %w[ボーカル2], "Bass" => %w[ベース], "Drums" => %w[ドラム3]) }
  let!(:other) { song("ほかの曲", "Vocal" => %w[ボーカル2], "Bass" => %w[ベース], "Drums" => %w[ドラム1 ドラム3]) }
  # 出演順は手で指定し、休憩1回を「ふつうの曲」の直後に手で置いた状態から始める。
  let(:params) do
    { start_time: "17:00", end_time: "22:00", band_minutes: "20", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "1", cleanup_minutes: "15",
      order: ["s#{target.id}", "s#{plain.id}", "b#{band_a.id}", "s#{other.id}"].join(","), breaks: "s#{plain.id}" }
  end

  # 描き直しの fetch を止めておく。release で本当に送って応答を渡し、error(状態) / offline で失敗させる。
  # 中止(AbortController)は効かないようにして、先に送った分の応答が後から届く場合を再現する。
  def hold_fetch
    page.execute_script(<<~JS)
      (function () {
        var realFetch = window.fetch.bind(window);
        window.__held = [];
        window.fetch = function (url, options) {
          var copy = Object.assign({}, options || {});
          delete copy.signal;
          return new Promise(function (resolve, reject) {
            var entry = { url: String(url), done: false };
            var settle = function () { setTimeout(function () { entry.done = true; }, 400); };
            entry.release = function () { realFetch(url, copy).then(function (response) { resolve(response); settle(); }, reject); };
            entry.error = function (status) { resolve(new Response('error', { status: status })); settle(); };
            entry.offline = function () { reject(new TypeError('Failed to fetch')); settle(); };
            window.__held.push(entry);
          });
        };
      })();
    JS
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
    use_desktop_viewport
    visit new_customer_session_path
    fill_in "customer_email", with: owner.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__lineup")
  end

  def item(title)
    find(:xpath, "//li[contains(@class, 'time-schedule__order-item')][.//span[contains(@class, 'time-schedule__order-title')][normalize-space(.)='#{title}']]")
  end

  def option(title, part, name)
    item(title).find("[data-part='#{part}'] .time-schedule__pick-option", text: name)
  end

  # 行の [候補名, チェック済みか, 出演状況]。
  def picks(title, part)
    row = Nokogiri::HTML.fragment(item(title)[:outerHTML])
    row.css("[data-part='#{part}'] .time-schedule__pick-option").map do |node|
      [node.at_css(".time-schedule__pick-name").text, node.at_css("input")["checked"].present?, node.at_css(".time-schedule__pick-counts").text]
    end
  end

  # 今チェックしている候補(押した直後は checked 属性が変わらないので、入力の状態で読む)。
  def checked(title, part)
    item(title).all("[data-part='#{part}'] .time-schedule__pick-option").select { |node| node.find("input", visible: :all).checked? }
               .map { |node| node.find(".time-schedule__pick-name").text }
  end

  def slot_titles
    lineup_doc(page).css(".time-schedule__order-list > [data-order-row]").map do |row|
      row["data-order-row"] == "break" ? "休憩" : row.at_css(".time-schedule__order-title").text.strip
    end
  end

  def held_count
    page.evaluate_script("window.__held.length")
  end

  def wait_held(count)
    Timeout.timeout(10) { sleep 0.05 until held_count >= count }
    expect(held_count).to eq count
  end

  # 止めている index 番目の通信で送った schedule[...]。
  def held_schedule(index)
    url = page.evaluate_script("window.__held[#{index}].url")
    Rack::Utils.parse_nested_query(url.split("?", 2).last).fetch("schedule")
  end

  def settle(index, action)
    page.execute_script("window.__held[#{index}].#{action}")
    Timeout.timeout(10) { sleep 0.05 until page.evaluate_script("window.__held[#{index}].done") }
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

  # 再計算した後の画面: 確定した時刻で、編集中・未更新の印が無く、Excelと全行一致する。
  def expect_recalculated
    expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順・休憩の位置で再計算しました。")
    expect(page).to have_no_css("[data-lineup-planned]", visible: true)
    expect(page).to have_no_css(".time-schedule__lineup--stale, [data-lineup-error]", visible: true)
    expect(excel_rows_for_lineup(download_rows)).to eq lineup_rows(page)
  end

  let(:moved_order) { ["ふつうの曲", "休憩", "ギター2本曲", "🎸 バンドA", "ほかの曲"] }

  it "候補の変更 → 曲順の移動のあと、先に送った応答が後から届いても、最後の選択・出演順・手動の休憩・予定時刻が残る" do
    initial = lineup_rows(page)
    hold_fetch

    option("ギター2本曲", "Gt", "ギター1").click
    wait_held(1)
    within(item("ふつうの曲")) { find("[data-order-jump]").select("1番目へ") }
    wait_held(2)
    # 1通目は移動前の順番、2通目は移動後の順番と候補の選択の両方を送っている。
    expect(held_schedule(0)["order"]).to eq params[:order]
    expect(held_schedule(1)["order"]).to eq ["s#{plain.id}", "s#{target.id}", "b#{band_a.id}", "s#{other.id}"].join(",")
    sent_picks = held_schedule(1).dig("members", target.id.to_s).values.grep(Hash).flat_map { |choice| choice.fetch("picks", []) }
    expect(sent_picks).to eq [people["ギター1"].id.to_s]

    # 後から送った分が先に届く。
    settle(1, "release()")
    wait_for_lineup
    planned = lineup_rows(page)
    expect(planned).not_to eq initial
    expect(slot_titles).to eq moved_order
    expect(checked("ギター2本曲", "Gt")).to eq %w[ギター1]
    expect(page).to have_css("[data-lineup-planned]", text: "予定時刻", visible: true)

    # 先に送った分(移動前の順番)が後から届いても捨てる。
    settle(0, "release()")
    expect(lineup_rows(page)).to eq planned
    expect(slot_titles).to eq moved_order
    expect(checked("ギター2本曲", "Gt")).to eq %w[ギター1]
    expect(find("#schedule_order", visible: false).value).to eq held_schedule(1)["order"]
    expect(find("#schedule_breaks", visible: false).value).to eq "s#{plain.id}"
    expect(page).to have_no_css(".time-schedule__lineup--loading, .time-schedule__lineup--stale")

    click_button "この内容で再計算"
    expect_recalculated
    expect(lineup_rows(page)).to eq planned
    expect(checked("ギター2本曲", "Gt")).to eq %w[ギター1]
  end

  it "応答を待っている間に「この内容で再計算」を押しても、最新の選択・出演順で再計算する" do
    hold_fetch
    option("ギター2本曲", "Dr", "ドラム1").click
    wait_held(1)
    within(item("ほかの曲")) { find("[data-order-jump]").select("1番目へ") }
    wait_held(2)
    # 描き直しを待たずに続けて選び、そのまま再計算する(止めた通信は1つも返さない)。
    option("ギター2本曲", "Dr", "ドラム2").click
    option("ギター2本曲", "Gt", "ギター2").click
    click_button "この内容で再計算"

    expect_recalculated
    expect(slot_titles).to eq ["ほかの曲", "ギター2本曲", "ふつうの曲", "休憩", "🎸 バンドA"]
    expect(lineup_part_names(item("ギター2本曲"), "Dr")).to eq %w[ドラム2]
    expect(lineup_part_names(item("ギター2本曲"), "Gt")).to eq %w[ギター2]
  end

  it "描き直せなかったときは選択を残し、時刻を「未更新」と示す。元に戻せば印が消え、選択を保ったまま再計算できる" do
    initial = lineup_rows(page)
    hold_fetch

    # サーバーのエラー。
    option("ギター2本曲", "Gt", "ギター1").click
    wait_held(1)
    settle(0, "error(500)")
    wait_for_lineup
    expect(page).to have_css(".time-schedule__lineup--stale")
    expect(page).to have_css("[data-lineup-planned]", exact_text: "時刻は未更新", visible: true)
    expect(page).to have_no_css("[data-lineup-planned]", text: "予定時刻")
    expect(page).to have_css("[data-lineup-error]", text: "予定時刻を更新できませんでした。表示中の時刻は編集前のものです。サーバーで計算できませんでした（500）")
    expect(page).to have_no_css("[data-lineup-edited]", visible: true)
    expect(page).to have_css("[data-lineup-download-stale]", visible: true)
    expect(checked("ギター2本曲", "Gt")).to eq %w[ギター1]
    expect(lineup_rows(page)).to eq initial

    # 選び直して表示中の内容に戻すと、通信せずに印を消す。
    option("ギター2本曲", "Gt", "ギター1").click
    expect(page).to have_no_css(".time-schedule__lineup--stale")
    expect(page).to have_no_css("[data-lineup-error], [data-lineup-planned]", visible: true)
    expect(held_count).to eq 1

    # 通信できない。
    option("ギター2本曲", "Gt", "ギター1").click
    wait_held(2)
    settle(1, "offline()")
    expect(page).to have_css("[data-lineup-error]", text: "通信できませんでした")
    expect(page).to have_css("[data-lineup-planned]", exact_text: "時刻は未更新", visible: true)

    # 続けて選び、描き直しを待たずに再計算する。
    option("ギター2本曲", "Gt", "ギター2").click
    wait_held(3)
    click_button "この内容で再計算"
    expect_recalculated
    expect(lineup_part_names(item("ギター2本曲"), "Gt")).to eq %w[ギター1 ギター2]
  end

  it "未選択は要調整。Gtは2人とも採用でき、Drは各回1人。Drを替えると外した人の出演曲数が別の曲の候補欄でも戻る" do
    expect(item("ギター2本曲").all(".time-schedule__pick-status").map(&:text)).to eq %w[要調整 要調整]
    expect(item("ギター2本曲").all(".time-schedule__pick-rule").map(&:text)).to eq %w[複数可 各回1人]
    expect(picks("ほかの曲", "Dr").first).to eq ["ドラム1", false, "エントリー2曲 → 出演0曲"]

    option("ギター2本曲", "Gt", "ギター1").click
    wait_for_lineup
    option("ギター2本曲", "Gt", "ギター2").click
    wait_for_lineup
    expect(checked("ギター2本曲", "Gt")).to eq %w[ギター1 ギター2]

    option("ギター2本曲", "Dr", "ドラム1").click
    wait_for_lineup
    expect(picks("ほかの曲", "Dr").first).to eq ["ドラム1", false, "エントリー2曲 → 出演1曲（1回）"]

    option("ギター2本曲", "Dr", "ドラム2").click
    wait_for_lineup
    expect(checked("ギター2本曲", "Dr")).to eq %w[ドラム2]
    expect(picks("ギター2本曲", "Dr").map(&:last)).to eq ["エントリー2曲 → 出演0曲", "エントリー1曲 → 出演1曲（1回）"]
    expect(picks("ほかの曲", "Dr").first).to eq ["ドラム1", false, "エントリー2曲 → 出演0曲"]
    expect(item("ギター2本曲")).to have_no_css(".time-schedule__pick-status")
    expect(item("ほかの曲").all(".time-schedule__pick-status").map(&:text)).to eq %w[要調整]
    editing = [picks("ギター2本曲", "Dr"), picks("ほかの曲", "Dr")]

    click_button "この内容で再計算"
    expect_recalculated
    expect([picks("ギター2本曲", "Dr"), picks("ほかの曲", "Dr")]).to eq editing
  end
end
