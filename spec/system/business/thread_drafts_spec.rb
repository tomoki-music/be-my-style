require "rails_helper"

# スレッドの入力欄の下書き(送信前の本文・返信先を端末に保存して復元する)を、実ブラウザ(ヘッドレス)で確認する。
# 端末の保存領域(localStorage)は例ごとに消してから始める。データはすべて架空。
RSpec.describe "Business スレッドの下書き(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let!(:other_thread) { ProjectThread.create!(project: project, customer: owner, title: "日程調整") }
  let!(:original) do
    ProjectChat.create!(project: project, project_thread: thread_record, customer: member, content_format: :plain, body: "デザイン案です。")
  end
  let(:draft_text) { "下書きの1行目\n下書きの2行目" }

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def clear_storage
    page.execute_script("window.localStorage.clear(); window.sessionStorage.clear();")
  end

  def textarea
    find("[data-thread-dock] .business-composer__textarea")
  end

  def type_draft(text = draft_text)
    textarea.set(text)
    # 入力中の自動保存(短い間隔)を待つ。
    expect(page).to have_draft_saved(text)
  end

  def stored_drafts
    page.evaluate_script(<<~JS)
      (function () {
        var out = {};
        for (var i = 0; i < localStorage.length; i++) {
          var key = localStorage.key(i);
          if (key.indexOf('nakama-thread-draft:') === 0) out[key] = JSON.parse(localStorage.getItem(key));
        }
        return out;
      })()
    JS
  end

  def draft_key(customer = me, thread = thread_record)
    "nakama-thread-draft:v1:#{customer.id}:#{thread.id}"
  end

  matcher :have_draft_saved do |text|
    match do |_page|
      Timeout.timeout(Capybara.default_max_wait_time) do
        sleep 0.1 until (stored_drafts[draft_key] || {})["body"].to_s.gsub("\r\n", "\n") == text
        true
      end
    rescue Timeout::Error
      false
    end
  end

  def sign_out_via_menu
    use_desktop_viewport
    find(".ba-sidenav__logout-form button").click
  end

  def start(customer = me)
    sign_in_via_business_form(customer)
    use_mobile_viewport
    clear_storage
    visit business_project_thread_path(project, thread_record)
  end

  it "再読み込み・別の画面へ移って戻る・ブラウザを閉じて開き直す(保存領域はそのまま)の後も、本文と返信先が戻る" do
    start
    within("#post-project_chat-#{original.id}") { click_link "返信" }
    type_draft
    expect(stored_drafts[draft_key]["replyToId"]).to eq original.id.to_s
    expect(stored_drafts.keys).to eq [draft_key]

    visit current_path
    expect(textarea.value).to eq draft_text
    expect(page).to have_css("[data-composer-draft-notice]", text: "下書きを復元しました。")
    expect(page).to have_css("[data-composer-reply]", visible: true, text: "佐藤メンバーさんへの返信")

    click_link "スレッド一覧へ"
    expect(page).to have_current_path(business_project_threads_path(project))
    page.go_back
    expect(textarea.value).to eq draft_text

    # 別のスレッドには出ない(スレッドごとに分ける)。
    visit business_project_thread_path(project, other_thread)
    expect(textarea.value).to eq ""
    expect(page).to have_no_css("[data-composer-draft-notice]", visible: true)

    # ブラウザを閉じて開き直した状態(ログインの記録だけが無くなり、端末の保存領域は残る)。
    page.driver.browser.manage.delete_all_cookies
    sign_in_via_business_form(me)
    visit business_project_thread_path(project, thread_record)
    expect(textarea.value).to eq draft_text
    expect(find("input[name='project_chat[reply_to_id]']", visible: :all).value).to eq original.id.to_s
  end

  it "送信に成功したら下書きを消し、失敗したら残す" do
    start
    type_draft
    # 返信先を、このスレッドに無い投稿にすり替えて送る(サーバー側で拒否される)。
    page.execute_script("document.querySelector(\"input[name='project_chat[reply_to_id]']\").value = '999999'")
    click_button "送信"
    expect(page).to have_text("返信先のメッセージが見つかりませんでした")
    expect(page).to have_no_css(".notifications > div", exact_text: "true")
    expect(textarea.value).to eq draft_text
    expect(stored_drafts[draft_key]).to be_present

    click_button "送信"
    expect(page).to have_text("送信しました")
    expect(ProjectChat.order(:id).last.body.gsub("\r\n", "\n")).to eq draft_text
    expect(stored_drafts).to eq({})
    expect(textarea.value).to eq ""

    visit current_path
    expect(textarea.value).to eq ""
    expect(page).to have_no_css("[data-composer-draft-notice]", visible: true)
  end

  it "スタンプを送ったときは返信先だけを外し、書きかけの本文は残す" do
    start
    within("#post-project_chat-#{original.id}") { click_link "返信" }
    type_draft
    find(".stamp-picker__toggle").click
    accept_confirm { first(".stamp-choice").click }
    expect(page).to have_text("送信しました")

    expect(ProjectChat.order(:id).last.reply_to).to eq original
    expect(stored_drafts[draft_key]["replyToId"]).to be_nil
    expect(textarea.value).to eq draft_text
    expect(page).to have_no_css("[data-composer-reply]", visible: true)
  end

  it "「下書きを破棄」で本文・返信先・保存した下書きを消す" do
    start
    within("#post-project_chat-#{original.id}") { click_link "返信" }
    type_draft
    visit current_path

    click_button "下書きを破棄"
    expect(textarea.value).to eq ""
    expect(page).to have_no_css("[data-composer-reply]", visible: true)
    expect(page).to have_no_css("[data-composer-draft-notice]", visible: true)
    expect(stored_drafts).to eq({})
  end

  it "返信先が削除されていたら、本文だけを戻して通常の投稿にする" do
    start
    within("#post-project_chat-#{original.id}") { click_link "返信" }
    type_draft
    original.destroy!

    visit current_path
    expect(textarea.value).to eq draft_text
    expect(page).to have_css("[data-composer-draft-notice]", text: "返信先のメッセージが見つからないため、通常の投稿として戻しました。")
    expect(page).to have_no_css("[data-composer-reply]", visible: true)
    expect(stored_drafts[draft_key]["replyToId"]).to be_nil
  end

  it "ファイルは戻せないので、本文だけを戻して選び直しを案内する" do
    start
    attach_file "project_chat[attachments][]", Rails.root.join("spec/fixtures/files/business_chat/photo.png"), make_visible: true
    type_draft
    expect(stored_drafts[draft_key]["hadAttachments"]).to be true

    visit current_path
    expect(textarea.value).to eq draft_text
    expect(page).to have_css("[data-composer-draft-notice]", text: "添付ファイルは復元されません。必要ならもう一度選んでください。")
    expect(page).to have_no_css(".business-composer__file")
  end

  it "7日を過ぎた下書きは消して戻さない" do
    start
    type_draft
    # スレッドを開いていない間に期限が過ぎた状態にする(開いている間は、離れるときの保存で期限が延びる)。
    visit business_project_threads_path(project)
    page.execute_script(<<~JS)
      var key = #{draft_key.to_json};
      var data = JSON.parse(localStorage.getItem(key));
      data.expiresAt = Date.now() - 1000;
      localStorage.setItem(key, JSON.stringify(data));
    JS

    visit business_project_thread_path(project, thread_record)
    expect(textarea.value).to eq ""
    expect(stored_drafts).to eq({})
  end

  it "ログアウトすると下書きを消し、同じブラウザで別の人がログインしても見えない" do
    start
    type_draft
    sign_out_via_menu
    expect(page).to have_no_css(".ba-sidenav")
    expect(stored_drafts).to eq({})

    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    expect(textarea.value).to eq ""
  end

  it "ログアウトせずに別の人に切り替わっても、前の人の下書きは表示せずに消す" do
    start
    type_draft
    page.driver.browser.manage.delete_all_cookies

    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    expect(textarea.value).to eq ""
    expect(page).to have_no_css("[data-composer-draft-notice]", visible: true)
    expect(stored_drafts).to eq({})
  end

  it "スレッドを閲覧できなくなった人には、下書きも入力欄も出さない" do
    start
    type_draft
    Business::Memberships::RevokeProjectAccess.call(project: project, customer: me, suspend: true, actor: owner)

    visit business_project_thread_path(project, thread_record)
    expect(page).to have_no_current_path(business_project_thread_path(project, thread_record))
    expect(page).to have_no_css(".business-composer__textarea")
    expect(page).to have_no_text(draft_text.lines.first.strip)
  end

  it "端末に保存できない環境でも、下書きなしで投稿できる" do
    sign_in_via_business_form(me)
    clear_storage
    script = page.driver.browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
      Object.defineProperty(window, 'localStorage', { get: function () { throw new Error('blocked'); } });
    JS
    visit business_project_thread_path(project, thread_record)

    textarea.set("保存できない環境の投稿")
    click_button "送信"
    expect(page).to have_text("送信しました")
    expect(ProjectChat.order(:id).last.body).to eq "保存できない環境の投稿"
    expect(page).to have_no_css("[data-composer-draft-notice]", visible: true)
  ensure
    # 同じブラウザで続けて動く例に影響させない。
    page.driver.browser.execute_cdp("Page.removeScriptToEvaluateOnNewDocument", identifier: script["identifier"]) if script
  end
end
