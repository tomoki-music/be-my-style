require "rails_helper"

# 一覧での見た目(背景色・アイコン・背景画像)を編集画面で選び、一覧で見分けられることを、スマホ幅と PC 幅の実ブラウザで確認する。
# データはすべて架空。
RSpec.describe "Business 一覧での見た目(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let!(:plain_project) { Project.create!(community: community, customer: owner, title: "そのままの企画") }

  before do
    CommunityCustomer.find_or_create_by!(community: community, customer: owner)
    [project, plain_project].each { |p| ProjectMember.create!(project: p, customer: owner) }
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  def shot(name, focus: nil)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.execute_script("document.querySelector(#{focus.to_json}).scrollIntoView({ block: 'center' })") if focus
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  # 要素の文字色と、実際に見えている背景(背景色・重ねた色)のコントラスト比。背景画像には重ねた色(88%)を使う。
  def contrast(selector, text_selector)
    page.evaluate_script(<<~JS)
      (function () {
        function rgb(str) { var m = str.match(/[\\d.]+/g).map(Number); return { r: m[0], g: m[1], b: m[2], a: m.length > 3 ? m[3] : 1 }; }
        function lum(c) {
          return [c.r, c.g, c.b].map(function (v) { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); })
            .reduce(function (sum, v, i) { return sum + v * [0.2126, 0.7152, 0.0722][i]; }, 0);
        }
        var box = document.querySelector(#{selector.to_json});
        var style = getComputedStyle(box);
        var bg = rgb(style.backgroundColor);
        var overlay = style.getPropertyValue('--ba-appearance-overlay').trim();
        if (style.backgroundImage.indexOf('url(') !== -1 && overlay) {
          var o = rgb(overlay);
          // 画像が真っ黒だった場合の最悪値(重ねた色だけで文字が読めるか)。
          bg = { r: o.r * o.a, g: o.g * o.a, b: o.b * o.a };
        }
        var fg = rgb(getComputedStyle(box.querySelector(#{text_selector.to_json})).color);
        var a = lum(fg), b = lum(bg);
        return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
      })()
    JS
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    key = label == "スマホ" ? "sp" : "pc"

    it "#{label}: プロジェクトの編集画面で色・アイコン・背景画像を選ぶと一覧のカードに出て、未設定のカードはそのまま。削除で色だけに戻る" do
      sign_in_via_business_form(owner)
      instance_exec(&viewport)
      visit edit_business_project_path(project)

      find("label.ba-appearance-choice", text: "ミント").click
      find("label.ba-appearance-choice", text: "ロケット").click
      attach_file "project_list_background_image_input", Rails.root.join("spec/fixtures/files/image_position/wide.png").to_s
      expect(page).to have_css("[data-image-position-field]:has(#project_list_background_image_input) [data-image-position-editor]:not([hidden])")
      expect(horizontal_overflow).to be <= 0
      shot("appearance_form_#{key}", focus: ".ba-appearance-fields")
      click_button "保存する"
      expect(page).to have_current_path(business_project_path(project), wait: 10)

      visit business_root_path
      card = find(".ba-project-card", text: "サイト制作")
      expect(card[:class]).to include("ba-appearance--mint", "ba-appearance--image")
      expect(card).to have_css(".ba-project-card__title", text: "🚀サイト制作")
      expect(find(".ba-project-card", text: "そのままの企画")[:class]).to eq "ba-project-card"
      expect(contrast(".ba-project-card.ba-appearance", ".ba-project-card__title")).to be >= 4.5
      expect(horizontal_overflow).to be <= 0
      shot("appearance_home_cards_#{key}", focus: "#my-projects")

      visit edit_business_project_path(project)
      check "project_remove_list_background_image"
      click_button "保存する"
      expect(page).to have_current_path(business_project_path(project), wait: 10)
      visit business_root_path
      card = find(".ba-project-card", text: "サイト制作")
      expect(card[:class]).to include("ba-appearance--mint")
      expect(card[:class]).not_to include("ba-appearance--image")
    end

    it "#{label}: スレッドの行・コミュニティのタイルも見分けられ、固定ピン・ボタン・文字が読める" do
      community.update!(list_color: "lemon", list_icon: "megaphone")
      thread = ProjectThread.create!(project: project, customer: owner, title: "日程調整", list_color: "rose", list_icon: "calendar", pinned_at: Time.current)
      thread.list_background_image.attach(io: File.open(Rails.root.join("spec/fixtures/files/image_position/tall.png")), filename: "tall.png")
      ProjectThread.general_for!(project)

      sign_in_via_business_form(owner)
      instance_exec(&viewport)
      visit business_project_threads_path(project)
      row = find(".ba-thread-list__item", text: "日程調整")
      # スレッドの画像は背景に敷かず、イメージ画像のサムネイルとして出す(絵文字はタイトルの前)。
      expect(row[:class]).to include("ba-thread-list__item--pinned", "ba-appearance--rose")
      expect(row[:class]).not_to include("ba-appearance--image")
      expect(row).to have_css(".ba-thread-list__thumb img")
      expect(row).to have_css(".ba-thread-list__heading", text: "📅")
      expect(row).to have_css(".ba-thread-pin-badge, .ba-thread-list__heading", text: "固定")
      expect(row).to have_css("button", text: "固定を解除")
      expect(contrast(".ba-thread-list__item.ba-appearance", ".ba-thread-list__title")).to be >= 4.5
      expect(find(".ba-thread-list__item", text: "全体トーク")[:class]).not_to include("ba-appearance")
      expect(horizontal_overflow).to be <= 0
      shot("appearance_thread_rows_#{key}")

      visit business_communities_path
      tile = find(".ba-community-tile", text: "制作コミュニティ")
      expect(tile[:class]).to include("ba-appearance--lemon")
      expect(tile).to have_css(".ba-community-tile__name", text: "📣制作コミュニティ")
      expect(contrast(".ba-community-tile.ba-appearance", ".ba-community-tile__name")).to be >= 4.5
      shot("appearance_community_tiles_#{key}")
    end
  end
end
