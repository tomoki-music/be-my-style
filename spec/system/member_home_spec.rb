require "rails_helper"

# ログイン後ホーム(/ と /business)を実ブラウザで確認する。データはすべて検証用の架空のもの。
RSpec.describe "ログイン後ホーム", type: :system, js: true do
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:host) { create(:customer, name: "運営テストユーザー", domain_name: "business") }
  let(:viewer) do
    create(:customer, :customer_with_parts, name: "ホーム確認ユーザー", onboarding_done: true).tap do |customer|
      CustomerDomain.create!(customer: customer, domain: business_domain)
    end
  end

  let!(:session_club) { community!("駅前セッションの会", music_domain, 1, introduction: "毎月第2土曜に駅前スタジオでセッションしています。初心者歓迎です。") }
  let!(:acoustic_club) { community!("週末アコースティック部", music_domain, 2, owner: viewer, introduction: "アコースティック編成で週末に集まるコミュニティです。") }
  let!(:planning_lab) { community!("地域イベント企画ラボ", business_domain, 3, introduction: "地域のイベントを企画・運営する仲間の集まりです。") }
  let!(:design_club) { community!("デザイン勉強会", business_domain, 4) }
  let!(:festival) { project!("夏祭りステージ運営", 1) }
  let!(:flyer) { project!("フライヤー制作", 2, customer: viewer) }
  let!(:streaming) { project!("配信機材の検討", 3) }
  # イベントはすべて画像なし。長い名前・長い会場名でも日付と名前が読めることを確かめる。
  let!(:outside_club) { community!("隣町バンドサークル", music_domain, 5) }
  # イベントはすべて画像なし。長い名前・長い会場名でも日付と名前が読めることを確かめる。
  let!(:long_event) do
    event!("駅前セッションの会 年末スペシャル 〜みんなで弾こう！オールジャンル大セッション大会2026 第12回〜", 1, place: "さいたま市大宮区 駅前ミュージックスタジオ 第3スタジオ(大部屋)")
  end
  let!(:other_events) { Array.new(5) { |i| event!("練習会#{i + 1}", i + 2, community: i.even? ? session_club : acoustic_club) } }
  let!(:outside_event) { event!("隣町の合同ライブ", 1, community: outside_club) }

  before do
    [session_club, acoustic_club, planning_lab].each { |community| CommunityCustomer.create!(community: community, customer: viewer) }
    Permit.create!(community: design_club, customer: viewer)
    ProjectMember.create!(project: festival, customer: viewer)
    ProjectJoinRequest.create!(project: streaming, customer: viewer)
  end

  def community!(name, domain, order, owner: host, introduction: "検証用のコミュニティです。")
    create(:community, name: name, domain: domain, owner: owner, introduction: introduction).tap do |community|
      community.update_columns(updated_at: order.minutes.ago)
    end
  end

  def project!(title, order, customer: host)
    Project.create!(community: planning_lab, customer: customer, title: title).tap { |project| project.update_columns(updated_at: order.minutes.ago) }
  end

  def event!(name, days_later, place: "MMMstudio", community: session_club)
    start_at = days_later.days.from_now.change(hour: 18, min: 30)
    create(:event, :event_with_songs, event_name: name, place: place, community: community,
      event_start_time: start_at, event_end_time: start_at + 3.hours, event_entry_deadline: start_at - 1.day)
  end

  # ホームのイベントカードの見出し(開催日・イベント名)が、詳細を開かなくても見えていて画面内に収まっていること。
  def event_heads_readable
    page.evaluate_script(<<~JS)
      (function () {
        var width = document.documentElement.clientWidth;
        return Array.from(document.querySelectorAll("#event-step .index-card")).every(function (card) {
          return [".index-card__date", ".index-card__title a"].every(function (selector) {
            var el = card.querySelector(selector);
            if (!el) return false;
            var r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0 && r.left >= 0 && r.right <= width + 0.5;
          });
        });
      })()
    JS
  end

  def sign_in_via_form(customer = viewer)
    visit new_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_current_path(root_path, wait: 10)
  end

  # CDP の viewport 上書きは描画済みのページでないと効かないため、ログイン後に呼ぶ。
  def set_viewport(width, height = 900)
    page.driver.browser.execute_cdp(
      "Emulation.setDeviceMetricsOverride",
      width: width, height: height, deviceScaleFactor: 1, mobile: width < 600
    )
  end

  # ホーム本文(/ は .member-home、/business は .ba-home)内の要素が画面外へはみ出さず、カード同士が重ならないこと。
  # 共通ヘッダーの既存の横はみ出し(SP)は別課題のため、本文だけを測る。
  def member_home_layout(root = ".member-home", card = ".member-home-card")
    page.evaluate_script(<<~JS, root, card)
      (function (root, card) {
        var width = document.documentElement.clientWidth;
        var overflow = 0;
        document.querySelectorAll(root + " *").forEach(function (el) {
          var r = el.getBoundingClientRect();
          if (r.width === 0 && r.height === 0) return;
          overflow = Math.max(overflow, r.right - width, -r.left);
        });
        var cards = Array.from(document.querySelectorAll(card)).map(function (el) { return el.getBoundingClientRect(); });
        var overlap = cards.some(function (a, i) {
          return cards.some(function (b, j) {
            return i < j && a.left < b.right - 1 && b.left < a.right - 1 && a.top < b.bottom - 1 && b.top < a.bottom - 1;
          });
        });
        var firstRow = cards.length ? cards.filter(function (r) { return Math.abs(r.top - cards[0].top) < 1; }).length : 0;
        return { overflow: Math.ceil(overflow), overlap: overlap, cards: cards.length, columns: firstRow };
      })(arguments[0], arguments[1])
    JS
  end

  def page_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  # 画面外(左右)にはみ出している要素。ヘッダー・メニューも含めたページ全体で測る。
  def clipped_elements(selector = "body *")
    page.evaluate_script(<<~JS, selector)
      (function (selector) {
        var width = document.documentElement.clientWidth;
        return Array.from(document.querySelectorAll(selector)).filter(function (el) {
          var r = el.getBoundingClientRect();
          return (r.width > 0 || r.height > 0) && (r.right > width + 0.5 || r.left < -0.5);
        }).map(function (el) { return el.tagName + "." + el.className; });
      })(arguments[0])
    JS
  end

  def screenshot!(name)
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  # ① が ② より上にあり、ホーム本文が横にはみ出さず、カードが重ならないこと。
  def flow_layout
    page.evaluate_script(<<~JS)
      (function () {
        var width = document.documentElement.clientWidth;
        var overflow = 0;
        document.querySelectorAll(".member-home *").forEach(function (el) {
          var r = el.getBoundingClientRect();
          if (r.width === 0 && r.height === 0) return;
          overflow = Math.max(overflow, r.right - width, -r.left);
        });
        var one = document.getElementById("community-step").getBoundingClientRect();
        var two = document.getElementById("event-step").getBoundingClientRect();
        var cards = Array.from(document.querySelectorAll(".member-home .index-card, .member-home-community")).map(function (el) { return el.getBoundingClientRect(); });
        var overlap = cards.some(function (a, i) {
          return cards.some(function (b, j) {
            return i < j && a.left < b.right - 1 && b.left < a.right - 1 && a.top < b.bottom - 1 && b.top < a.bottom - 1;
          });
        });
        return { overflow: Math.ceil(overflow), ordered: one.bottom <= two.top, overlap: overlap };
      })()
    JS
  end

  # ① と ② の間の「▼」が、すき間の中央に収まり、見出しの文節が途中で折り返されていないこと。
  def step_arrow_and_heading
    page.evaluate_script(<<~JS)
      (function () {
        var one = document.getElementById("community-step").getBoundingClientRect();
        var two = document.getElementById("event-step");
        var box = two.getBoundingClientRect();
        var arrow = getComputedStyle(two, "::before");
        var top = box.top + parseFloat(arrow.top);
        var width = parseFloat(arrow.width);
        var height = parseFloat(arrow.height);
        var lineHeight = function (el) { return parseFloat(getComputedStyle(el).lineHeight); };
        var phrasesOneLine = Array.from(document.querySelectorAll(".member-home-step__phrase")).every(function (el) {
          return el.getClientRects().length === 1 && el.getBoundingClientRect().height <= lineHeight(el) + 1;
        });
        var eyebrows = Array.from(document.querySelectorAll(".member-home-step__eyebrow")).map(function (el) {
          return { size: parseFloat(getComputedStyle(el).fontSize), weight: getComputedStyle(el).fontWeight };
        });
        return {
          width: width,
          inGap: top >= one.bottom + 4 && top + height <= box.top - 4,
          centered: Math.abs(box.width / 2 - (two.clientLeft + parseFloat(arrow.left))) < 1,
          phrasesOneLine: phrasesOneLine,
          eyebrows: eyebrows
        };
      })()
    JS
  end

  def sign_in_as_new_member(name, &block)
    member = create(:customer, :customer_with_parts, name: name, onboarding_done: true)
    block&.call(member)
    sign_in_via_form(member)
    member
  end

  { 375 => 1, 768 => 2, 1280 => 3 }.each do |width, columns|
    it "幅#{width}px: 参加済みは ①参加中のコミュニティ → ②参加先のイベント の順で崩れず、はみ出さない" do
      sign_in_via_form
      set_viewport(width, width < 600 ? 2400 : 1500)
      visit root_path

      expect(page).to have_css("#community-step .member-home-community", count: 2)
      expect(all("#community-step .member-home-community__name").map(&:text)).to contain_exactly("駅前セッションの会", "週末アコースティック部")
      expect(page).to have_css("#event-step .index-card", count: 5)
      expect(page).to have_no_text("隣町の合同ライブ")
      expect(page).to have_no_css("#my-projects, #my-communities, .slider, .parallax, .top-cta")
      expect(flow_layout).to eq("overflow" => 0, "ordered" => true, "overlap" => false)
      expect(step_arrow_and_heading).to include(
        "width" => (width < 600 ? 32 : 36), "inGap" => true, "centered" => true, "phrasesOneLine" => true,
        "eyebrows" => [{ "size" => (width < 600 ? 20 : 24), "weight" => "800" }] * 2
      )
      expect(event_heads_readable).to be true
      first_row = page.evaluate_script(%(Array.from(document.querySelectorAll("#event-step .index-card")).filter(function (c, i, all) { return Math.abs(c.getBoundingClientRect().top - all[0].getBoundingClientRect().top) < 1; }).length))
      expect(first_row).to eq columns
      if width < 768
        expect(page).to have_css("#event-step .index-card__meta", text: "駅前ミュージックスタジオ", visible: :visible, match: :first)
        expect(page).to have_no_css("#event-step .index-card__panel", visible: :visible)
      else
        expect(page).to have_css("#event-step .index-card__media img", visible: :visible, count: 5)
      end
      screenshot!("member_home_joined_#{width}")
    end
  end

  [375, 1280].each do |width|
    it "幅#{width}px: 未参加は ①「コミュニティを探す」が主ボタンで、②は参加後の流れだけ" do
      sign_in_as_new_member("未参加テストユーザー")
      set_viewport(width, width < 600 ? 1200 : 900)
      visit root_path

      expect(page).to have_css("#community-step.is-current a.member-home-step__primary", text: "コミュニティを探す", visible: :visible)
      expect(page).to have_css("#event-step .member-home-guide li", count: 3)
      expect(page).to have_no_css("#event-step .index-card")
      expect(page).to have_no_text("駅前セッションの会")
      expect(flow_layout).to eq("overflow" => 0, "ordered" => true, "overlap" => false)
      expect(step_arrow_and_heading).to include(
        "width" => (width < 600 ? 32 : 36), "inGap" => true, "centered" => true, "phrasesOneLine" => true,
        "eyebrows" => [{ "size" => (width < 600 ? 20 : 24), "weight" => "800" }] * 2
      )
      screenshot!("member_home_unjoined_#{width}")
    end
  end

  it "幅375px: /business のホームも崩れず、はみ出さない" do
    sign_in_via_form
    set_viewport(375, 2200)
    visit business_root_path

    expect(page).to have_css("nav.ba-bottomnav", visible: :visible)
    expect(page).to have_no_css(".hero-section, .business-top-slider, .header_container--business")
    # Business のホームには音楽コミュニティ(駅前セッションの会・週末アコースティック部)を出さない。
    expect(member_home_layout(".ba-home", ".ba-circle-item, .ba-project-card")).to include("overflow" => 0, "overlap" => false, "cards" => 5)
    expect(page).to have_no_text("駅前セッションの会")
    expect(page).to have_no_text("週末アコースティック部")
    expect(page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")).to be <= 0
    screenshot!("member_home_business_375")
  end

  it "幅1280px: /business のホーム" do
    sign_in_via_form
    set_viewport(1280, 1300)
    visit business_root_path

    expect(page).to have_css("nav.ba-sidenav", visible: :visible)
    expect(member_home_layout(".ba-home", ".ba-project-card")).to include("overflow" => 0, "overlap" => false, "columns" => 3)
    screenshot!("member_home_business_1280")
  end

  context "幅375px: ヘッダーを含むページ全体" do
    it "/ はページ全体が横にはみ出さず、SP メニュー(アバター)を開くと全項目が画面内で押せる" do
      sign_in_via_form
      set_viewport(375)
      visit root_path

      expect(page_overflow).to be <= 0
      expect(clipped_elements).to eq []
      expect(page).to have_css("#open .sp-menu-open", visible: :visible)

      find("#open").click
      expect(page).to have_css(".customer-menu-sp a", text: "コミュニティ一覧", visible: :visible, wait: 5)
      expect(clipped_elements(".customer-menu-sp a, .customer-menu-sp button, .customer-menu-sp summary")).to eq []
      expect(page_overflow).to be <= 0
      find(".customer-menu-sp a", text: "コミュニティ一覧").click
      expect(page).to have_current_path(public_communities_path, wait: 10)
    end

    it "/business はページ全体が横にはみ出さず、下部ナビとメニューの全項目が画面内で押せる" do
      sign_in_via_form
      set_viewport(375)
      visit business_root_path

      expect(page_overflow).to be <= 0
      expect(clipped_elements).to eq []
      expect(clipped_elements(".ba-bottomnav a, .ba-bottomnav button")).to eq []

      find("button#baMenuToggle").click
      expect(page).to have_css("#baMenuSheet a", text: "タイムライン", visible: :visible, wait: 5)
      expect(clipped_elements("#baMenuSheet a, #baMenuSheet button")).to eq []
      expect(page_overflow).to be <= 0
    end
  end

  context "利用者の種類ごとの見え方" do
    it "申請中だけ: 承認待ちとして見せ、参加済みとして扱わず、申請先のイベントも出さない" do
      sign_in_as_new_member("申請中テストユーザー") { |member| Permit.create!(community: session_club, customer: member) }
      set_viewport(375, 1300)
      visit root_path

      expect(page).to have_css("#community-step a.member-home-step__primary", text: "コミュニティを探す")
      expect(page).to have_css("#community-step .member-home-community--pending", text: "駅前セッションの会")
      expect(find("#community-step .member-home-community--pending .member-home-community__status").text).to eq "承認待ち"
      expect(page).to have_no_text(long_event.event_name)
      expect(page_overflow).to be <= 0
      screenshot!("member_home_pending_375")
    end

    it "参加先の開催予定が0件: 空の案内と、ほかのイベント一覧への補助リンクを出す" do
      quiet = community!("静かなサークル", music_domain, 6)
      sign_in_as_new_member("0件テストユーザー") { |member| CommunityCustomer.create!(community: quiet, customer: member) }
      set_viewport(375, 1100)
      visit root_path

      expect(page).to have_css("#community-step .member-home-community", text: "静かなサークル")
      expect(page).to have_css("#event-step .member-home__empty", text: "参加中のコミュニティで、現在予定されているイベントはありません")
      expect(page).to have_no_css("#event-step .index-card")
      find("#event-step a", text: "ほかのイベントも見る").click
      expect(page).to have_current_path(public_events_path(status: "upcoming"), wait: 10)
    end

    it "Business(NAKAMA)の参加先・申請先・プロジェクトは音楽側に出さず、NAKAMA のホームには出す" do
      sign_in_via_form
      set_viewport(1280, 1300)
      visit root_path

      expect(page).to have_no_text("地域イベント企画ラボ")
      expect(page).to have_no_text("デザイン勉強会")
      expect(page).to have_no_text("夏祭りステージ運営")
      expect(page).to have_no_text("Business")
      expect(page).to have_no_css(%(.member-home a[href^="/business"]))

      visit business_root_path
      expect(page).to have_css("#my-communities .ba-circle-item__name", text: "地域イベント企画ラボ")
      expect(page).to have_text("夏祭りステージ運営")
    end
  end

  it "コミュニティ詳細・イベント詳細・ほかのコミュニティ/イベントへ移動できる" do
    sign_in_via_form

    within("#community-step") { find(%(a[aria-label="駅前セッションの会の詳細を見る"])).click }
    expect(page).to have_current_path(public_community_path(session_club), wait: 10)

    visit root_path
    within("#event-step") { click_link long_event.event_name }
    expect(page).to have_current_path(public_event_path(long_event), wait: 10)

    visit root_path
    within("#community-step") { click_link "ほかのコミュニティを探す" }
    expect(page).to have_current_path(public_communities_path, wait: 10)

    visit root_path
    within("#event-step") { click_link "ほかのイベントも見る" }
    expect(page).to have_current_path(public_events_path(status: "upcoming"), wait: 10)
  end
end
