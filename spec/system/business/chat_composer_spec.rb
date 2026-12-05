require "rails_helper"

# Business のプロジェクトチャット / コミュニティ タイムラインの入力欄を実ブラウザで確認する。
# 書式なしの入力欄・添付の選択と取り消し・スタンプ・画像の拡大表示・横はみ出し。
RSpec.describe "Business チャット入力欄", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "チャット確認ユーザー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新規事業", description: "説明") }
  let(:fixtures) { Rails.root.join("spec/fixtures/files/business_chat") }

  before do
    CommunityCustomer.find_or_create_by!(customer: owner, community: community)
    CommunityCustomer.find_or_create_by!(customer: member, community: community)
    project.members << member
  end

  def sign_in_via_business_form(customer = member)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def textarea
    find(".business-composer__textarea")
  end

  # PC 版はヘッダーが position: sticky になり、ローカルの headless Chrome ではネイティブの
  # クリック・キー入力がイベント化されない既知の問題がある(PR #178)。PC では DOM 経由で操作する。
  def press(element)
    @dom_input ? page.execute_script("arguments[0].click()", element) : element.click
  end

  def type_text(text)
    if @dom_input
      page.execute_script("arguments[0].value = arguments[1]; arguments[0].dispatchEvent(new Event('input'))", textarea, text)
    else
      textarea.set(text)
    end
  end

  def press_escape
    if @dom_input
      page.execute_script("document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))")
    else
      find("body").send_keys(:escape)
    end
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  { "PC" => -> { use_desktop_viewport; @dom_input = true }, "スマホ" => -> { use_mobile_viewport } }.each do |label, viewport|
    it "#{label}: 書式なしの入力欄で、改行・日本語・HTML に似た文字を添付付きで送信できる" do
      sign_in_via_business_form
      instance_exec(&viewport)
      visit business_project_thread_path(project, ProjectThread.default_for(project))

      # 書式ボタン・プレビューは無く、本文の入力欄だけ。
      expect(page).to have_no_css("[role='toolbar'], [data-format], [data-composer-tab]")
      expect(page).to have_no_button("太字")
      expect(page).to have_no_button("プレビュー")
      # スレッドの入力欄は画面下部に固定し、1行から入力に合わせて伸ばす(thread_dock_spec で確認)。
      expect(textarea[:rows]).to eq "1"

      # 添付: 2件選んで1件取り消す
      attach_file "project_chat[attachments][]", [fixtures.join("photo.png"), fixtures.join("sample.pdf")], make_visible: true
      expect(page).to have_css(".business-composer__file", count: 2)
      press(find("button[aria-label='「sample.pdf」の添付を取り消す']"))
      expect(page).to have_css(".business-composer__file", count: 1)
      expect(page).to have_text("photo.png")

      # 許可しない形式は画面でも案内する
      attach_file "project_chat[attachments][]", fixtures.join("tool.exe"), make_visible: true
      expect(page).to have_css(".business-composer__error", text: "「tool.exe」は添付できない形式です。添付できるのは#{BusinessChatContent.allowed_types_description}です。")
      expect(page).to have_css(".business-composer__file", count: 1)

      expect(horizontal_overflow).to be <= 0

      body = "**画像を共有します**\n<b>太字ではない</b> <script>alert(1)</script>\n明日 10:00 から 5>3 の件"
      type_text(body)
      press(find_button("送信"))

      expect(page).to have_text("送信しました")
      chat = ProjectChat.last
      expect(chat).to be_content_format_plain
      # ブラウザはフォーム送信時に改行を CRLF にする(表示時に LF へそろえる)。
      expect(chat.body.gsub("\r\n", "\n")).to eq body
      expect(chat.attachments.map { |a| a.filename.to_s }).to eq ["photo.png"]
      within(".ba-bubble__body") do
        expect(page).to have_css(".business-chat-plain br", count: 2, visible: :all)
        expect(page).to have_text("**画像を共有します**")
        expect(page).to have_text("<b>太字ではない</b> <script>alert(1)</script>")
        expect(page).to have_text("明日 10:00 から 5>3 の件")
        expect(page).to have_no_css("strong, b, script")
        expect(page).to have_css("img.business-chat-images__thumb")
      end
      page.save_screenshot(Rails.root.join("tmp/screenshots/plain_composer_thread_#{label == "PC" ? 1280 : 375}.png").to_s)

      # サムネイルから拡大表示し、Esc で閉じる
      press(find(".business-chat-images__link"))
      expect(page).to have_css(".business-lightbox", visible: :visible)
      press_escape
      expect(page).to have_no_css(".business-lightbox", visible: :visible)

      expect(horizontal_overflow).to be <= 0
    end
  end

  { "PC" => -> { use_desktop_viewport; @dom_input = true }, "スマホ" => -> { use_mobile_viewport } }.each do |label, viewport|
    it "#{label}: 添付はクリップアイコンだけで、制限は合わないファイルを選んだときだけ理由と一緒に出す" do
      sign_in_via_business_form
      instance_exec(&viewport)
      thread_path = business_project_thread_path(project, ProjectThread.default_for(project))
      visit thread_path

      # 初期表示: アイコンだけのボタン(44px 四方)。制限の説明・エラーは出さない。
      button = find(".business-composer__attach-btn")
      expect(button.text.strip).to eq ""
      expect(button).to have_css("i.fa-paperclip", visible: :all)
      size = page.evaluate_script("(function (r) { return [r.width, r.height]; })(arguments[0].getBoundingClientRect())", button)
      expect(size).to all(be >= 44)
      expect(page).to have_no_text("10MB")
      expect(page).to have_no_text("最大5件")
      expect(page).to have_no_css(".business-composer__error", visible: :visible)

      # キーボード: ファイル入力はフォーカスでき、読み上げ名は「ファイルを添付」。フォーカス時は枠が見える。
      input = find("input[type='file'][aria-label='ファイルを添付']", visible: :all)
      page.execute_script("arguments[0].focus()", input)
      expect(page.evaluate_script("document.activeElement === arguments[0]", input)).to be true
      expect(page.evaluate_script("getComputedStyle(arguments[0]).outlineStyle !== 'none' || getComputedStyle(arguments[0]).boxShadow !== 'none'", button)).to be true

      type_text("添付の確認です")
      page.save_screenshot(Rails.root.join("tmp/screenshots/attach_icon_initial_#{label == "PC" ? 1280 : 375}.png").to_s)

      # 選択と取り消し
      attach_file "project_chat[attachments][]", [fixtures.join("photo.png"), fixtures.join("sample.pdf")], make_visible: true
      expect(page).to have_css(".business-composer__file", count: 2)
      expect(page).to have_text("photo.png")
      press(find("button[aria-label='「sample.pdf」の添付を取り消す']"))
      expect(page).to have_css(".business-composer__file", count: 1)

      # 容量超過: 理由と制限だけを出し、選択済みのファイルと本文は残す。
      attach_file "project_chat[attachments][]", Rails.root.join("spec/fixtures/11megabytes_sample.png"), make_visible: true
      expect(page).to have_css(".business-composer__error", text: "1ファイル10MB以内で選択してください（「11megabytes_sample.png」は超えています）。")
      expect(page).to have_no_text("添付できるのは最大5件")
      expect(page).to have_css(".business-composer__file", count: 1)
      expect(textarea.value).to eq "添付の確認です"
      page.save_screenshot(Rails.root.join("tmp/screenshots/attach_icon_error_#{label == "PC" ? 1280 : 375}.png").to_s)

      # 合うファイルを選び直すとエラーは消える
      attach_file "project_chat[attachments][]", fixtures.join("memo.docx"), make_visible: true
      expect(page).to have_no_css(".business-composer__error", visible: :visible)
      expect(page).to have_css(".business-composer__file", count: 2)

      # 件数超過: 上限まで追加し、超えた分だけ外す
      # 選んだファイルは送信時に読まれるため、一時フォルダは送信が終わるまで残す。
      dir = Dir.mktmpdir
      extra = %w[a b c d].map do |name|
        FileUtils.cp(fixtures.join("photo.png"), File.join(dir, "#{name}.png"))
        File.join(dir, "#{name}.png")
      end
      attach_file "project_chat[attachments][]", extra, make_visible: true
      expect(page).to have_css(".business-composer__error", text: "添付できるのは最大5件です（「d.png」は追加していません）。")
      expect(page).to have_no_text("10MB以内")
      expect(page).to have_css(".business-composer__file", count: 5)

      # 1件取り消すとエラーは消える
      press(find("button[aria-label='「c.png」の添付を取り消す']"))
      expect(page).to have_no_css(".business-composer__error", visible: :visible)

      # 非対応形式
      attach_file "project_chat[attachments][]", fixtures.join("icon.svg"), make_visible: true
      expect(page).to have_css(".business-composer__error", text: "「icon.svg」は添付できない形式です。")
      expect(page).to have_no_text("10MB以内")
      expect(page).to have_css(".business-composer__file", count: 4)

      expect(horizontal_overflow).to be <= 0

      # 正常送信(有効な4件だけが届く)
      press(find_button("送信"))
      expect(page).to have_text("送信しました")
      expect(ProjectChat.last.attachments.map { |a| a.filename.to_s }).to contain_exactly("photo.png", "memo.docx", "a.png", "b.png")
      expect(page).to have_no_css(".business-composer__error", visible: :visible)
      expect(textarea.value).to eq ""
    ensure
      FileUtils.remove_entry(dir) if dir
    end
  end

  it "サーバー側で添付を受け付けなかったときも、入力した本文は入力欄に戻る" do
    sign_in_via_business_form
    use_mobile_viewport
    page.execute_script("window.localStorage.clear()")
    visit business_project_thread_path(project, ProjectThread.default_for(project))

    # 拡張子は PDF だが中身が違うファイルは、画面では通りサーバー側の検証で弾かれる。
    textarea.set("中身が違うファイルです")
    attach_file "project_chat[attachments][]", fixtures.join("disguised.pdf"), make_visible: true
    find_button("送信").click

    expect(page).to have_text("「disguised.pdf」は添付できない形式です")
    expect(textarea.value).to eq "中身が違うファイルです"
    expect(ProjectChat.count).to eq 0
    # 添付は戻せないので、選び直しを案内する。
    expect(page).to have_css("[data-composer-draft-notice]", text: "添付ファイルは復元されません")

    # スレッドの入力欄は下書きを端末に保存するので、再読み込みしても本文が戻る。
    visit current_path
    expect(textarea.value).to eq "中身が違うファイルです"
    expect(page).to have_css("[data-composer-draft-notice]", text: "下書きを復元しました。")
  end

  { 1280 => -> { use_desktop_viewport; @dom_input = true }, 375 => -> { use_mobile_viewport } }.each do |width, viewport|
    it "幅#{width}px: オーナーはお知らせに書式なしで改行付きの投稿ができ、はみ出さない" do
      sign_in_via_business_form(owner)
      instance_exec(&viewport)
      visit business_community_path(community)

      expect(page).to have_no_css("[role='toolbar'], [data-composer-tab]")
      page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", textarea)
      page.save_screenshot(Rails.root.join("tmp/screenshots/plain_composer_timeline_#{width}.png").to_s)

      type_text("来週の定例について\n議題は https://example.com/agenda にまとめました。")
      press(find_button("お知らせを投稿"))

      expect(page).to have_text("お知らせを投稿しました")
      post = CommunityPost.last
      expect(post).to be_content_format_plain
      within(".ba-post__body", match: :first) do
        expect(page).to have_css(".business-chat-plain br", count: 1, visible: :all)
        expect(page).to have_link("https://example.com/agenda", href: "https://example.com/agenda")
      end
      expect(horizontal_overflow).to be <= 0
    end
  end

  it "一般メンバーはお知らせを閲覧だけでき、過去のスタンプ・投稿は表示したまま" do
    CommunityPost.create!(community: community, customer: owner, body: "来週はお休みです")
    CommunityPost.create!(community: community, customer: member, stamp_type: "thanks")
    sign_in_via_business_form
    use_mobile_viewport
    visit business_community_path(community)

    within("#timeline") do
      expect(page).to have_css("h2", text: "お知らせ")
      expect(page).to have_text("来週はお休みです")
      expect(page).to have_css(".business-chat-stamp img[alt='ありがとう']")
      expect(page).to have_text("投稿できるのは、コミュニティのオーナー・運営者です。")
      expect(page).to have_no_css(".business-composer__textarea")
      expect(page).to have_no_css(".business-stamp-picker")
    end
    expect(horizontal_overflow).to be <= 0
    page.save_screenshot(Rails.root.join("tmp/screenshots/community_announcements_member_sp.png").to_s)
  end
end
