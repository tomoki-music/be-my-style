require "rails_helper"

# スマホ幅(375px)で、出演順を「○番目へ」「上へ」「下へ」で並べ替えて再計算し、おまかせ順へ戻せること。
# 計算の中身は spec/services/events/time_schedule_manual_order_spec.rb、画面とExcelの一致は request spec。
RSpec.describe "タイムスケジュールの出演順の編集(スマホ幅)", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "出演順ライブ",
                                                 event_start_time: 3.days.from_now.change(hour: 17), event_end_time: 3.days.from_now.change(hour: 22),
                                                 event_entry_deadline: 2.days.from_now)
                .tap { |record| record.songs.each(&:destroy!) }
  end
  let(:people) do
    Hash.new do |hash, name|
      hash[name] = FactoryBot.create(:customer, name: name).tap do |customer|
        CommunityCustomer.find_or_create_by!(customer: customer, community: event.community)
      end
    end
  end

  before do
    event.community.update!(owner_id: owner.id)
    position = 0
    %w[曲1 曲2 曲3 曲4].each do |name|
      song = FactoryBot.create(:song, event: event, song_name: name, position: position += 1)
      { "Vocal" => "ボーカル", "Drums" => "ドラムC", "Bass" => "ベース" }.each do |part, person|
        JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
      end
    end
    { "バンドA" => %w[A曲1 A曲2], "バンドB" => %w[B曲1], "未登録バンド" => [] }.each do |name, titles|
      songs = titles.map { |title| FactoryBot.create(:song, event: event, song_name: title, position: position += 1) }
      event.event_bands.create!(name: name, selected_song_ids: songs.map(&:id))
    end

    visit new_customer_session_path
    fill_in "customer_email", with: owner.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  def editor_titles
    all(".time-schedule__order-item .time-schedule__order-title").map(&:text)
  end

  # 進行表の出演枠(バンド・セッション)の1行目。
  def table_slots
    all(".time-schedule__row--band td:nth-child(6), .time-schedule__row--session td:nth-child(6)").map { |td| td.text.lines.first.strip }
  end

  def changeover_count
    all(".time-schedule__row--changeover").size
  end

  def item(title)
    find(".time-schedule__order-item", text: title)
  end

  def layout
    page.evaluate_script(<<~JS)
      (function () {
        var vw = document.documentElement.clientWidth;
        var targets = Array.from(document.querySelectorAll('.time-schedule__order-item, .time-schedule__order-move, .time-schedule__order-jump, .time-schedule__order-apply, .time-schedule__order-reset'));
        var outside = targets.filter(function (el) { var r = el.getBoundingClientRect(); return r.width > 0 && (r.left < -0.5 || r.right > vw + 0.5); }).length;
        var heights = Array.from(document.querySelectorAll('.time-schedule__order-move, .time-schedule__order-jump')).map(function (el) { return el.getBoundingClientRect().height; });
        return { vw: vw, scroll: document.documentElement.scrollWidth, outside: outside, minHeight: Math.min.apply(null, heights) };
      })()
    JS
  end

  it "375pxで離れた位置へ移動して再計算し、プレビューの順番・転換が変わり、おまかせ順にも戻せる" do
    visit public_event_time_schedule_path(event)
    use_mobile_viewport(width: 375, height: 812)
    expect(page.evaluate_script("window.innerWidth")).to eq 375
    fill_in "schedule_break_count", with: 0
    click_button "進行表をプレビュー"
    expect(page).to have_css(".time-schedule__preview")

    auto_order = table_slots
    expect(auto_order.size).to eq 7
    auto_end = find(".time-schedule__summary-item", text: "終了予定").find("dd").text
    auto_changeovers = changeover_count

    find(".time-schedule__order-summary").click
    expect(page).to have_css(".time-schedule__order-item", count: 7)
    expect(editor_titles.map { |title| title.delete_prefix("🎸 ") }).to eq auto_order.map { |title| title.delete_prefix("🎸 ") }
    metrics = layout
    expect(metrics["scroll"]).to be <= metrics["vw"]
    expect(metrics["outside"]).to eq 0
    expect(metrics["minHeight"]).to be >= 44

    # 最後の枠を1番目へ(離れた位置への移動)、バンドを曲の間へ、上へ・下へ。
    last_title = editor_titles.last
    within(item(last_title)) { find("[data-order-jump]").select("1番目へ") }
    expect(editor_titles.first).to eq last_title
    expect(item(last_title).find(".time-schedule__order-number").text).to eq "1"
    within(item(last_title)) { expect(find("[data-order-move=up]")).to be_disabled }

    band_a_index = editor_titles.index("🎸 バンドA")
    target = editor_titles.index("曲1") <= 1 ? 3 : 2
    within(item("🎸 バンドA")) { find("[data-order-jump]").select("#{target}番目へ") }
    expect(editor_titles.index("🎸 バンドA")).to eq(target - 1), "from #{band_a_index}"
    within(item("曲4")) { click_button "下へ" } unless editor_titles.last == "曲4"
    within(item("曲2")) { click_button "上へ" } unless editor_titles.first == "曲2"
    edited = editor_titles
    expect(edited).not_to eq auto_order
    expect(find(".time-schedule__order-apply").value.split(",").size).to eq 7

    click_button "この順番で再計算"
    expect(page).to have_css(".time-schedule__order-notice", text: "指定した出演順で再計算しました。")
    expect(URI(page.current_url).fragment).to eq "time-schedule-order" # 再計算後も一覧の位置に戻る
    expect(editor_titles).to eq edited
    expect(table_slots).to eq edited
    expect(page).to have_css(".time-schedule__summary-item", text: "主催者が指定した順番")
    manual_end = find(".time-schedule__summary-item", text: "終了予定").find("dd").text
    expect(changeover_count).to be > auto_changeovers
    expect(manual_end).to be > auto_end
    metrics = layout
    expect(metrics["scroll"]).to be <= metrics["vw"]
    expect(metrics["outside"]).to eq 0

    # 持ち時間を変えて再計算しても手動順のまま。
    fill_in "schedule_changeover_minutes", with: 5
    click_button "設定を変えて再計算"
    expect(page).to have_css(".time-schedule__summary-item", text: /転換\d+回×5分/)
    expect(table_slots).to eq edited

    click_button "出演順をおまかせに戻す"
    expect(page).to have_css(".time-schedule__order-notice", text: "おまかせ順（ドラム → ベース → 元の曲順）に戻して再計算しました。")
    expect(table_slots).to eq auto_order
    expect(page).not_to have_css(".time-schedule__summary-item", text: "主催者が指定した順番")
  end
end
