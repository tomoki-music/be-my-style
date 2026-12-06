require "rails_helper"

# スマホ幅(375px)で、時間の調整案を読み比べて適用・取消できること。案の中身は spec/services/events/time_schedule_adjustments_spec.rb。
RSpec.describe "タイムスケジュールの時間の調整案(スマホ幅)", type: :system, js: true do
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, customer: owner, event_name: "調整案ライブ",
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
    12.times do |index|
      song = FactoryBot.create(:song, event: event, song_name: "セッション#{index + 1}", position: index + 1)
      { "Vocal" => "ボーカル", "Drums" => index.even? ? "ドラムA" : "ドラムB", "Bass" => "ベース" }.each do |part, person|
        JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
      end
    end
    %w[バンド1 バンド2 バンド3 バンド4 個別30分バンド].each { |name| event.event_bands.create!(name: name) }

    visit new_customer_session_path
    fill_in "customer_email", with: owner.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  def fill_base_settings
    solo = event.event_bands.find_by!(name: "個別30分バンド")
    select "40分", from: "schedule_band_minutes"
    select "8分", from: "schedule_session_song_minutes"
    select "30分", from: "schedule_band_overrides_#{solo.id}"
    { prep_minutes: 30, changeover_minutes: 10, break_minutes: 10, break_count: 1, cleanup_minutes: 30 }.each do |key, value|
      fill_in "schedule_#{key}", with: value
    end
  end

  def layout
    page.evaluate_script(<<~JS)
      (function () {
        var vw = document.documentElement.clientWidth;
        var outside = Array.from(document.querySelectorAll('.time-schedule__plan, .time-schedule__plan-apply, .time-schedule__adjust-button, .time-schedule__revert, .time-schedule__plan-result-item'))
          .filter(function (el) { var r = el.getBoundingClientRect(); return r.width > 0 && (r.left < -0.5 || r.right > vw + 0.5); }).length;
        var plans = Array.from(document.querySelectorAll('.time-schedule__plan')).map(function (el) { return Math.round(el.getBoundingClientRect().width); });
        var fonts = Array.from(document.querySelectorAll('.time-schedule__plan-changes li, .time-schedule__plan-result dd')).map(function (el) { return parseFloat(getComputedStyle(el).fontSize); });
        return { vw: vw, scroll: document.documentElement.scrollWidth, outside: outside, plans: plans, minFont: Math.min.apply(null, fonts.concat([99])) };
      })()
    JS
  end

  it "375pxで案を縦に読み比べ、適用・取消でき、手で変えた後の古い案は適用されない" do
    visit public_event_time_schedule_path(event)
    use_mobile_viewport(width: 375, height: 812)
    expect(page.evaluate_script("window.innerWidth")).to eq 375
    fill_base_settings
    click_button "進行表をプレビュー"
    expect(page).to have_css(".time-schedule__summary-item--over", text: "106分超過")

    click_button "時間の調整案を見る"
    expect(page).to have_css(".time-schedule__plan", count: 3)
    metrics = layout
    expect(metrics["scroll"]).to be <= metrics["vw"]
    expect(metrics["outside"]).to eq 0
    expect(metrics["plans"]).to all(be >= 300) # 1列に縦並び(案ごとに全幅で読める)
    expect(metrics["minFont"]).to be >= 12
    expect(page).to have_select("schedule_band_minutes", selected: "40分") # 見ただけでは変わらない

    within(".time-schedule__plan[data-plan='combined']") do
      expect(page).to have_content("当日の機材入れ替えに使えるのは1回5分です")
      expect(page).to have_content("21:59")
      click_button "この案で再計算"
    end
    expect(page).to have_css(".time-schedule__adjust-applied", text: "「複数項目を組み合わせる案」で再計算しました。")
    expect(page).to have_select("schedule_band_minutes", selected: "30分")
    expect(page).to have_select("schedule_session_song_minutes", selected: "7分")
    expect(find("#schedule_changeover_minutes").value).to eq "5"
    expect(page).to have_css(".time-schedule__summary-item", text: "余り1分")
    metrics = layout
    expect(metrics["scroll"]).to be <= metrics["vw"]
    expect(metrics["outside"]).to eq 0

    click_link "元の設定に戻す"
    expect(page).to have_select("schedule_band_minutes", selected: "40分")
    expect(find("#schedule_changeover_minutes").value).to eq "10"
    expect(page).to have_css(".time-schedule__summary-item--over", text: "106分超過")
    expect(page).to have_css(".time-schedule__plan", count: 3)

    # 案が出ている状態で設定を手で変えてから、古い案のボタンを押す。
    select "35分", from: "schedule_band_minutes"
    within(".time-schedule__plan[data-plan='combined']") { click_button "この案で再計算" }
    expect(page).to have_css(".time-schedule__adjust-notice", text: "調整案は適用していません")
    expect(page).to have_select("schedule_band_minutes", selected: "35分")
    expect(find("#schedule_changeover_minutes").value).to eq "10"
    expect(page).to have_css(".time-schedule__summary-item--over", text: "86分超過")
  end
end
