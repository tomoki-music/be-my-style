require "rails_helper"

# コミュニティ・イベント・活動報告一覧のカード表示。
# PC: グリッドで並び、同じ行のカードの高さと画像枠(4:3)が揃う(長いタイトル・画像なし・縦長画像を含む)。
# スマホ(375px): タイトル+詳細ボタンだけを並べ、押したカードだけ開く。横にはみ出さず、開いた中から詳細へ進める。
#
# 他の system spec と同じ理由(このheadless Chrome環境では実クリックがDOMへ反映されないことがある)で、
# クリックは page.execute_script で行う。
RSpec.describe "一覧カード(コミュニティ・イベント・活動報告)", type: :system do
  before { driven_by :selenium_chrome_headless }
  after { reset_viewport_override }

  let(:long_title) { "とても長いタイトルのテスト" * 8 }

  let(:viewer) { create(:customer, name: "閲覧メンバー") }
  let(:owner) { create(:customer, name: "主催メンバー") }
  let(:community) { create(:community, name: "基準コミュニティ", owner_id: owner.id) }

  def attach_tall_image(attachment)
    attachment.attach(io: File.open(Rails.root.join("spec/fixtures/files/image_position/tall.png")), filename: "tall.png", content_type: "image/png")
  end

  def sign_in_via_form(target)
    visit new_customer_session_path
    fill_in "customer_email", with: target.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  def js_click(selector)
    page.execute_script("document.querySelector(#{selector.to_json}).click()")
  end

  def card_metrics
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll('.index-card-grid > .index-card')).map(function (card) {
        var rect = card.getBoundingClientRect();
        var media = card.querySelector('.index-card__media').getBoundingClientRect();
        return { top: Math.round(rect.top), height: Math.round(rect.height), mediaWidth: media.width, mediaHeight: media.height };
      })
    JS
  end

  def panel_states
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll('.index-card-grid > .index-card')).map(function (card) {
        return getComputedStyle(card.querySelector('.index-card__panel')).display !== 'none';
      })
    JS
  end

  # 一覧の箱と各カードが画面幅に収まり、カードの中身も横にはみ出していないこと。
  def expect_no_horizontal_overflow
    result = page.evaluate_script(<<~JS)
      (function () {
        var viewport = document.documentElement.clientWidth;
        var grid = document.querySelector('.index-card-grid').getBoundingClientRect();
        var cards = Array.from(document.querySelectorAll('.index-card-grid > .index-card'));
        return {
          gridFits: grid.left >= 0 && grid.right <= viewport,
          cardsFit: cards.every(function (card) {
            var rect = card.getBoundingClientRect();
            return rect.right <= viewport && card.scrollWidth <= card.clientWidth;
          })
        };
      })()
    JS
    expect(result).to eq("gridFits" => true, "cardsFit" => true)
  end

  def expect_aligned_desktop_cards
    metrics = card_metrics
    rows = metrics.group_by { |m| m["top"] }.values
    expect(rows.first.size).to be >= 3
    rows.each { |row| expect(row.map { |m| m["height"] }.uniq.size).to eq(1) }
    metrics.each { |m| expect(m["mediaHeight"] / m["mediaWidth"]).to be_within(0.01).of(0.75) }
    expect(page).to have_no_css(".index-card__toggle", visible: :visible)
  end

  def expect_mobile_accordion(detail_link_text:, show_path:)
    expect(page).to have_css(".index-card__toggle", visible: :visible, minimum: 2)
    expect(panel_states).to all(be false)
    expect_no_horizontal_overflow

    js_click(".index-card-grid > .index-card:nth-child(1) .index-card__toggle")
    expect(page).to have_css(".index-card-grid > .index-card:nth-child(1).is-open .index-card__toggle[aria-expanded='true']", text: "閉じる ▲")
    expect(panel_states.first).to be true
    expect(panel_states.drop(1)).to all(be false)
    expect_no_horizontal_overflow

    js_click(".index-card-grid > .index-card:nth-child(1) .index-card__toggle")
    expect(page).to have_no_css(".index-card-grid > .index-card.is-open")
    expect(panel_states).to all(be false)

    js_click(".index-card-grid > .index-card:nth-child(1) .index-card__toggle")
    within(".index-card-grid > .index-card:nth-child(1) .index-card__panel") do
      expect(page).to have_link(detail_link_text, href: show_path)
    end
    page.execute_script(<<~JS)
      Array.from(document.querySelectorAll('.index-card-grid > .index-card:nth-child(1) .index-card__actions a'))
        .find(function (a) { return a.textContent.trim() === #{detail_link_text.to_json}; }).click();
    JS
    expect(page).to have_current_path(show_path, wait: 10)
  end

  def go_to_next_page
    js_click(".pagination a[rel='next']")
    expect(page).to have_current_path(/page=2/, wait: 10)
    expect(page).to have_css(".index-card-grid > .index-card", count: 1)
  end

  before do
    [viewer, owner].each { |member| CommunityCustomer.find_or_create_by!(customer: member, community: community) }
  end

  describe "コミュニティ一覧" do
    let!(:communities) do
      long = create(:community, name: long_title[0, 30], owner_id: owner.id)
      tall = create(:community, name: "縦長画像のコミュニティ", owner_id: owner.id)
      attach_tall_image(tall.community_image)
      [community, long, tall] + create_list(:community, 3, owner_id: owner.id)
    end

    it "PCでは揃ったグリッド、スマホでは折りたたみで表示され、ページ送りもできる" do
      sign_in_via_form(viewer)
      visit public_communities_path
      use_desktop_viewport
      expect(page).to have_css(".index-card-grid > .index-card", count: 5)
      expect_aligned_desktop_cards

      use_mobile_viewport(width: 375)
      go_to_next_page

      visit public_communities_path
      use_mobile_viewport(width: 375)
      first_community = Community.find(page.evaluate_script("document.querySelector('.index-card-grid > .index-card').id").delete_prefix("community-"))
      expect_mobile_accordion(detail_link_text: "コミュニティ詳細へ", show_path: public_community_path(first_community))
    end
  end

  describe "イベント一覧" do
    let!(:events) do
      base = { community: community, customer: owner, event_end_time: 3.days.from_now, event_entry_deadline: 1.day.from_now }
      long = create(:event, :event_with_songs, **base, event_name: long_title, event_start_time: 6.days.from_now)
      tall = create(:event, :event_with_songs, **base, event_name: "縦長画像のイベント", event_start_time: 5.days.from_now)
      attach_tall_image(tall.event_image)
      others = (1..4).map { |n| create(:event, :event_with_songs, **base, event_name: "イベント#{n}", event_start_time: (5 - n).days.from_now) }
      [long, tall] + others
    end

    it "PCでは揃ったグリッド、スマホでは折りたたみで表示され、ページ送りもできる" do
      sign_in_via_form(viewer)
      visit public_events_path
      use_desktop_viewport
      expect(page).to have_css(".index-card-grid > .index-card", count: 5)
      expect_aligned_desktop_cards

      use_mobile_viewport(width: 375)
      go_to_next_page

      visit public_events_path
      use_mobile_viewport(width: 375)
      expect_mobile_accordion(detail_link_text: "イベント詳細へ", show_path: public_event_path(events.first))
    end
  end

  describe "活動報告一覧" do
    let!(:activities) do
      others = (1..4).map { |n| create(:activity, customer: owner, title: "活動#{n}", created_at: (n + 2).days.ago) }
      tall = create(:activity, customer: owner, title: "縦長画像の活動", created_at: 2.days.ago)
      attach_tall_image(tall.activity_image)
      long = create(:activity, customer: owner, title: long_title, keep: "キープ" * 30, created_at: 1.day.ago)
      [long, tall] + others
    end

    it "PCでは揃ったグリッド、スマホでは折りたたみで表示され、ページ送りもできる" do
      sign_in_via_form(viewer)
      visit public_activities_path
      use_desktop_viewport
      expect(page).to have_css(".index-card-grid > .index-card", count: 5)
      expect_aligned_desktop_cards

      use_mobile_viewport(width: 375)
      go_to_next_page

      visit public_activities_path
      use_mobile_viewport(width: 375)
      expect_mobile_accordion(detail_link_text: "活動ログを見る", show_path: public_activity_path(activities.first))
    end
  end
end
