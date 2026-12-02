require "rails_helper"

# プロジェクト詳細の折りたたみ(最初は名前と「詳細を見る」だけ)と、限定公開の一覧・詳細の見え方を実ブラウザで確認する。データはすべて架空。
RSpec.describe "Business プロジェクト詳細の折りたたみと限定公開", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business", onboarding_done: true, name: "青山 葵") }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "地域企画ラボ", introduction: "地域の企画好きの集まりです。") }
  let(:long_description) do
    "商店街のお店を取材して、魅力を伝える記事をつくります。\n" \
      "毎月2本の記事を目標に、取材・撮影・執筆を分担します。\n" \
      "3行目：初めての人も歓迎です。\n" \
      "4行目：取材先はみんなで相談して決めます。\n\n" \
      "## 募集したい人\n- 写真が好きな人\n- 文章を書くのが好きな人\n\n最後の行：月1回オンラインで集まります。"
  end
  let(:long_project) { Project.create!(community: community, customer: owner, title: "商店街の魅力発信", description: long_description) }
  let(:short_project) { Project.create!(community: community, customer: owner, title: "短い企画", description: "1行だけの概要です。") }

  before { CommunityCustomer.create!(community: community, customer: owner) }

  def set_viewport(width, height = 900)
    page.driver.browser.execute_cdp(
      "Emulation.setDeviceMetricsOverride",
      width: width, height: height, deviceScaleFactor: 1, mobile: width < 600
    )
  end

  def sign_in_as(target)
    visit new_business_customer_session_path
    fill_in "customer_email", with: target.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  def shot(name, focus: nil, block: "start")
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.execute_script("document.querySelector(#{focus.to_json}).scrollIntoView({ block: #{block.to_json} })") if focus
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  def visible?(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var el = document.querySelector(#{selector.to_json});
        // 閉じた details の中身は content-visibility で隠れる(大きさは残る)ため、checkVisibility で判定する。
        return !!el && el.checkVisibility({ contentVisibilityAuto: true, visibilityProperty: true });
      })()
    JS
  end

  [375, 1280].each do |width|
    it "幅#{width}px: 最初は名前と「詳細を見る」の直後にスレッド欄。押すと概要の全文(改行を含む)・カバー・テーマ、「詳細を閉じる」で戻る" do
      long_project.update!(theme: "商店街を元気に")
      sign_in_as(owner)
      set_viewport(width)
      visit business_project_path(long_project)

      expect(page).to have_css("h1", text: "商店街の魅力発信")
      toggle = find("#project-details > summary")
      expect(toggle).to have_text("詳細を見る")
      expect(visible?("#project-about-body")).to be false
      expect(visible?(".ba-project-details__cover")).to be false
      expect(page).to have_no_text("商店街を元気に")
      # 見出しカードのすぐ下がスレッド欄。
      expect(page.evaluate_script("document.querySelector('.ba-project-head').nextElementSibling.id")).to eq "threads"
      expect(horizontal_overflow).to be <= 0
      shot("project_details_collapsed_#{width}")

      toggle.click
      expect(page).to have_css("#project-details[open]")
      expect(toggle).to have_text("詳細を閉じる")
      expect(visible?("#project-about-body")).to be true
      expect(visible?(".ba-project-details__cover")).to be true
      expect(page).to have_text("商店街を元気に")
      %w[商店街のお店を取材して 毎月2本の記事を目標に 4行目：取材先はみんなで相談して決めます。 写真が好きな人 最後の行：月1回オンラインで集まります。].each do |text|
        expect(page).to have_css("#project-about-body", text: text)
      end
      expect(page.evaluate_script("document.querySelectorAll('#project-about-body br').length")).to be >= 3
      expect(horizontal_overflow).to be <= 0
      shot("project_details_expanded_#{width}")

      toggle.click
      expect(page).to have_no_css("#project-details[open]")
      expect(toggle).to have_text("詳細を見る")
      expect(visible?("#project-about-body")).to be false
    end
  end

  it "URL の #about で開いたときは、折りたたみを開いて概要を見せる" do
    sign_in_as(owner)
    set_viewport(375, 812)
    visit business_project_path(short_project, anchor: "about")
    expect(page).to have_css("#project-details[open]")
    expect(page).to have_css("#project-about-body", text: "1行だけの概要です。", visible: :visible)
  end

  it "限定公開のプロジェクトは一覧に出ず、URLからは限定公開のしるし付きで開け、編集画面から通常公開に戻せる" do
    long_project
    hidden = Project.create!(community: community, customer: owner, title: "限定の企画", description: "URLだけで共有します。", visibility: :unlisted)
    sign_in_as(owner)
    set_viewport(375, 812)

    visit business_community_path(community)
    within("#projects") do
      expect(page).to have_text("商店街の魅力発信")
      expect(page).to have_no_text("限定の企画")
    end
    shot("unlisted_community_projects_375", focus: "#projects")

    visit business_projects_path
    expect(page).to have_text("商店街の魅力発信")
    expect(page).to have_no_text("限定の企画")
    shot("unlisted_projects_index_375")

    visit business_project_path(hidden)
    expect(page).to have_css(".ba-status--unlisted", text: "限定公開")
    expect(horizontal_overflow).to be <= 0
    shot("unlisted_project_show_375")

    visit edit_business_project_path(hidden)
    expect(page).to have_select("project_visibility", selected: "限定公開")
    expect(page).to have_text("一覧・検索には表示されません。URLからの閲覧には既存の閲覧条件が適用されます")
    shot("unlisted_project_edit_375", focus: "#project_visibility", block: "center")
    select "通常公開", from: "project_visibility"
    click_button "保存する"

    expect(page).to have_current_path(business_project_path(hidden))
    expect(page).to have_no_css(".ba-status--unlisted")
    visit business_projects_path
    expect(page).to have_text("限定の企画")
  end
end
