require "rails_helper"
require "net/http"
require "zip"

# 「演奏メンバーを調整」で白日の担当をAさんからBさんに替えたとき、候補欄(別の曲の候補欄も)と人別一覧の
# 「エントリー○曲 → 出演○曲（○回）」が再計算前に両方の人で変わり、再計算後の一覧・進行表と一致することを確かめる。
RSpec.describe "タイムスケジュールの出演曲数(候補の入れ替え)", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "出演曲数ライブ",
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
  let(:long_name) { "ベンジャミン・タカハシ・ヴァンデンベルグ" }
  # Aさん: 白日・曲2・曲3・曲4(Dr。ドラム1に絞る) = 4曲。Bさん: 白日・曲5・曲6(Dr。ドラム2に絞る) = 3曲。
  let!(:hakujitsu) { song("白日", "Vocal" => ["Aさん", "Bさん", long_name], "Bass" => ["ベース"]) }
  let!(:song4) do
    song("曲2", "Vocal" => ["Aさん"])
    song("曲3", "Vocal" => ["Aさん"])
    song("曲4", "Vocal" => ["ボーカル"], "Drums" => %w[Aさん ドラム1])
  end
  let!(:song6) do
    song("曲5", "Guitar" => ["Bさん"])
    song("曲6", "Vocal" => ["ボーカル"], "Drums" => %w[Bさん ドラム2])
  end
  let(:params) do
    { start_time: "17:00", end_time: "21:00", band_minutes: "30", session_song_minutes: "8", prep_minutes: "15",
      changeover_minutes: "10", break_minutes: "10", break_count: "0", cleanup_minutes: "15",
      members: { song4.id.to_s => { "Drums" => { mode: "single", first: people["ドラム1"].id.to_s } },
                 song6.id.to_s => { "Drums" => { mode: "single", first: people["ドラム2"].id.to_s } } } }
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

  def pick(name)
    "schedule_members_#{hakujitsu.id}_vocal_pick_#{people[name].id}"
  end

  # 白日のVo候補欄の「名前 => 件数」。
  def pick_counts
    find("[data-member-song='#{hakujitsu.id}'] [data-member-part='Vocal']").all(".time-schedule__member-pick", visible: :all).to_h do |label|
      [label.find(".time-schedule__member-pick-name", visible: :all).text(:all), label.find(".time-schedule__member-counts", visible: :all).text(:all)]
    end
  end

  def people_counts
    all(".time-schedule__overview-person", visible: :all).to_h do |details|
      [details.find(".time-schedule__overview-person-name", visible: :all).text(:all),
       details.find(".time-schedule__overview-person-counts", visible: :all).text(:all)]
    end
  end

  # 曲4のDrの選択肢(別の曲の候補欄)に出るAさんの件数。
  def song4_option
    find("#schedule_members_#{song4.id}_drums_first option[data-person-id='#{people['Aさん'].id}']", visible: :all).text(:all)
  end

  def entry_snapshot
    JoinPartCustomer.joins(:join_part).where(join_parts: { song_id: event.songs.select(:id) }).order(:id).pluck(:id, :join_part_id, :customer_id)
  end

  def a_and_b
    people_counts.slice("Aさん", "Bさん")
  end

  def preview_rows
    Nokogiri::HTML(page.html).css(".time-schedule__table tbody tr").map do |tr|
      tr.css("td").map { |td| td.children.map { |node| node.name == "br" ? "\n" : (node["data-cell-members"] ? "" : node.text) }.join.strip }
    end
  end

  # 画面の「Excelでダウンロード」と同じ経路で .xlsx を取り、進行表の行を読み戻す。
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

  # 調整した曲の担当行(内容欄の2行目)。調整が要らない曲には担当行が無い(Excelのレイアウトどおり)。
  def member_lines(rows)
    rows.select { |cells| cells[4] == "セッション" && cells[5].include?("\n担当：") }.to_h { |cells| cells[5].split("\n", 2) }
  end

  def selected_counts(song, part = "drums")
    find("#schedule_members_#{song.id}_#{part}_first", visible: :all).find(:xpath, "..").find("[data-member-selected-counts]", visible: :all)
  end

  it "PC幅: 白日をAさん→Bさんに替えると、再計算前に両方の人の出演が2曲ずつになり、再計算後の一覧・進行表と一致する" do
    before_entries = entry_snapshot
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__preview")
    use_desktop_viewport(width: 1280, height: 900)
    find(".time-schedule__overview-tab", text: "人別の出演状況").click

    select "同じ回に出演（人数をチェックで選ぶ）", from: "schedule_members_#{hakujitsu.id}_vocal_mode"
    check pick("Aさん")
    expect(pick_counts).to eq("Aさん" => "エントリー4曲 → 出演3曲（3回）", "Bさん" => "エントリー3曲 → 出演1曲（1回）",
                              long_name => "エントリー1曲 → 出演0曲")
    expect(a_and_b).to eq("Aさん" => "エントリー4曲 → 出演3曲（3回）", "Bさん" => "エントリー3曲 → 出演1曲（1回）")
    expect(song4_option).to eq "Aさん：エントリー4曲 → 出演3曲（3回）"
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__table td", text: "担当：Vo Aさん／Ba ベース")
    expect(page).to have_no_css("[data-overview-dirty]", visible: true)
    # PC幅ではプルダウンの文字が切れないので、直下の件数は出さない。
    expect(page).to have_no_css("[data-member-selected-counts]", visible: true)
    before_excel = download_rows
    expect(before_excel).to eq preview_rows
    expect(member_lines(before_excel)).to eq("白日" => "担当：Vo Aさん／Ba ベース", "曲4" => "担当：Vo ボーカル／Dr ドラム1",
                                             "曲6" => "担当：Vo ボーカル／Dr ドラム2")
    find(".time-schedule__overview-tab", text: "人別の出演状況").click
    expect(a_and_b).to eq("Aさん" => "エントリー4曲 → 出演3曲（3回）", "Bさん" => "エントリー3曲 → 出演1曲（1回）")

    # 入れ替え。押す前の段階で、外した人・採用した人・別の曲の候補欄がそろって変わる。
    uncheck pick("Aさん")
    expect(a_and_b).to eq("Aさん" => "エントリー4曲 → 出演2曲（2回）", "Bさん" => "エントリー3曲 → 出演1曲（1回）")
    check pick("Bさん")
    expect(page).to have_css("[data-overview-dirty]", visible: true)
    editing = [people_counts, pick_counts]
    expect(editing[0].slice("Aさん", "Bさん")).to eq("Aさん" => "エントリー4曲 → 出演2曲（2回）", "Bさん" => "エントリー3曲 → 出演2曲（2回）")
    expect(editing[1]).to eq("Aさん" => "エントリー4曲 → 出演2曲（2回）", "Bさん" => "エントリー3曲 → 出演2曲（2回）",
                             long_name => "エントリー1曲 → 出演0曲")
    expect(song4_option).to eq "Aさん：エントリー4曲 → 出演2曲（2回）"

    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__table td", text: "担当：Vo Bさん／Ba ベース")
    expect(page).to have_no_css("[data-overview-dirty]", visible: true)
    expect([people_counts, pick_counts]).to eq editing
    expect(song4_option).to eq "Aさん：エントリー4曲 → 出演2曲（2回）"
    after_excel = download_rows
    expect(after_excel).to eq preview_rows
    expect(member_lines(after_excel)).to eq member_lines(before_excel).merge("白日" => "担当：Vo Bさん／Ba ベース")
    # 全員分の曲数は既知の期待値で確かめる(Excelには調整が要らない曲のVo・Gtの名前が無く、Excelだけでは数え直せない)。
    expect(people_counts).to eq("Aさん" => "エントリー4曲 → 出演2曲（2回）", "Bさん" => "エントリー3曲 → 出演2曲（2回）",
                                long_name => "エントリー1曲 → 出演0曲", "ベース" => "エントリー1曲 → 出演1曲（1回）",
                                "ボーカル" => "エントリー2曲 → 出演2曲（2回）", "ドラム1" => "エントリー1曲 → 出演1曲（1回）",
                                "ドラム2" => "エントリー1曲 → 出演1曲（1回）")
    expect(entry_snapshot).to eq before_entries
  end

  it "375px: 長い名前と曲数を候補欄で一緒に読め、横にはみ出さない" do
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__preview")
    use_mobile_viewport(width: 375, height: 812)
    expect(page.evaluate_script("window.innerWidth")).to eq 375

    select "同じ回に出演（人数をチェックで選ぶ）", from: "schedule_members_#{hakujitsu.id}_vocal_mode"
    check pick("Bさん")
    label = find(".time-schedule__member-pick", text: long_name)
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", label.native)
    counts = label.find(".time-schedule__member-counts")
    expect(counts.text).to eq "エントリー1曲 → 出演0曲"
    expect(pick_counts["Bさん"]).to eq "エントリー3曲 → 出演2曲（2回）"
    box = ->(node) { page.evaluate_script("(function (el) { var r = el.getBoundingClientRect(); return [r.left, r.right]; })(arguments[0])", node.native) }
    label_box = box.call(label)
    [label.find(".time-schedule__member-pick-name"), counts].each do |node|
      left, right = box.call(node)
      expect(left).to be >= label_box[0] - 0.5
      expect(right).to be <= label_box[1] + 0.5
    end
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
  end

  it "375px: プルダウンの直下に選んでいる人の件数を全文で出し、選び直しと別の曲での採用の変更に人別一覧と同時に追従する" do
    visit public_event_time_schedule_path(event, schedule: params)
    expect(page).to have_css(".time-schedule__preview")
    use_mobile_viewport(width: 375, height: 812)
    expect(page.evaluate_script("window.innerWidth")).to eq 375
    a_counts = -> { people_counts.fetch("Aさん") }

    # 初期表示(サーバーが出した値)。白日は未選択なのでAさんは曲2・曲3の2曲。
    expect(selected_counts(song4).text(:all)).to eq "エントリー1曲 → 出演1曲（1回）"
    expect(a_counts.call).to eq "エントリー4曲 → 出演2曲（2回）"

    # 曲4のDrをドラム1 → Aさんに選び直す。
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", find("#schedule_members_#{song4.id}_drums_first").native)
    select "Aさん：エントリー4曲 → 出演2曲（2回）", from: "schedule_members_#{song4.id}_drums_first"
    expect(selected_counts(song4)).to have_text("エントリー4曲 → 出演3曲（3回）")
    expect(a_counts.call).to eq "エントリー4曲 → 出演3曲（3回）"
    expect(people_counts.fetch("ドラム1")).to eq "エントリー1曲 → 出演0曲"
    node = selected_counts(song4)
    field = node.find(:xpath, "..")
    expect(node.native.size.width).to be <= field.native.size.width
    expect(node.native.location.x).to be >= field.native.location.x

    # 別の曲(白日)でAさんを採用・取消すると、曲4の直下の数字と人別一覧が一緒に変わる。
    select "同じ回に出演（人数をチェックで選ぶ）", from: "schedule_members_#{hakujitsu.id}_vocal_mode"
    check pick("Aさん")
    expect(selected_counts(song4)).to have_text("エントリー4曲 → 出演4曲（4回）")
    expect(a_counts.call).to eq selected_counts(song4).text
    uncheck pick("Aさん")
    expect(selected_counts(song4)).to have_text("エントリー4曲 → 出演3曲（3回）")
    expect(a_counts.call).to eq selected_counts(song4).text

    # 未選択にすると空(表示しない)。
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", find("#schedule_members_#{song6.id}_drums_first").native)
    select "選んでください", from: "schedule_members_#{song6.id}_drums_first"
    expect(selected_counts(song6).text(:all)).to eq ""
    expect(selected_counts(song6)).not_to be_visible
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 375
  end
end
