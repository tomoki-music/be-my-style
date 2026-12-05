require "rails_helper"

# スレッドの未読: 開いたときの移動(指定の投稿 > 最初の未読 > 最新)と、表示した範囲に応じた既読位置の更新を、
# 実ブラウザ(ヘッドレス)で確認する。データはすべて架空。
RSpec.describe "Business スレッドの未読(ブラウザ)", type: :system, js: true do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:me) { create(:customer, name: "わたし", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "佐藤メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作", description: "サイトを作ります。") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let(:fixtures) { Rails.root.join("spec/fixtures/files/business_chat") }

  before do
    [owner, me, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    [me, member].each { |customer| ProjectMember.create!(project: project, customer: customer) }
  end

  def chat(customer, body)
    ProjectChat.create!(project: project, project_thread: thread_record, customer: customer, content_format: :plain, body: body)
  end

  def long_chats(customer, count, label)
    Array.new(count) { |i| chat(customer, "#{label}#{i + 1}件目です。" * 8) }
  end

  def read_up_to!(chat_record)
    ProjectThreadRead.create!(customer: me, project_thread: thread_record, last_read_chat_id: chat_record.id)
  end

  def read_position
    ProjectThreadRead.last_read_chat_id_for(me, thread_record)
  end

  def wait_for_read_position(timeout: Capybara.default_max_wait_time)
    Timeout.timeout(timeout) do
      loop do
        value = read_position
        return value if yield(value)

        sleep 0.1
      end
    end
  rescue Timeout::Error
    read_position
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def open_thread(anchor: nil)
    visit business_project_thread_path(project, thread_record, anchor: anchor)
    expect(page).to have_css("[data-thread-unread]")
    settle
  end

  # 開いたときの移動と、画像の読み込みによる合わせ直しが終わるのを待つ(読み込みが済み、スクロール位置が 0.9 秒止まるまで)。
  # 画面外の画像は遅延読み込み(loading="lazy")なので、すべての画像の読み込みは待たない。
  def settle
    history = []
    Timeout.timeout(8) do
      loop do
        sleep 0.3
        history << page.evaluate_script("document.readyState === 'complete' ? window.scrollY : null")
        break if history.last && history.last(3).size == 3 && history.last(3).uniq.size == 1
      end
    end
  end

  # 要素が見えている範囲(上部バーの下〜入力欄・下部ナビの上)に収まっているか。
  def fully_visible?(selector)
    page.evaluate_script(<<~JS)
      (function () {
        var el = document.querySelector(#{selector.to_json});
        var r = el.getBoundingClientRect();
        var top = 0, bottom = window.innerHeight;
        var bar = document.querySelector('.ba-topbar');
        if (bar && bar.getClientRects().length) top = bar.getBoundingClientRect().bottom;
        ['[data-thread-dock]', '.ba-bottomnav'].forEach(function (s) {
          var e = document.querySelector(s);
          if (e && e.getClientRects().length) bottom = Math.min(bottom, e.getBoundingClientRect().top);
        });
        return r.top >= top - 1 && r.bottom <= bottom + 1;
      })()
    JS
  end

  def scroll_y
    page.evaluate_script("window.scrollY")
  end

  def user_scroll_to(y)
    page.execute_script("window.dispatchEvent(new WheelEvent('wheel', { deltaY: -100 })); window.scrollTo(0, #{y});")
  end

  def scroll_through_to_bottom
    20.times do
      page.execute_script("window.dispatchEvent(new WheelEvent('wheel', { deltaY: 200 })); window.scrollBy(0, 200);")
      sleep 0.1
      break if page.evaluate_script("window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 2")
    end
  end

  def shot(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    key = label == "スマホ" ? "sp" : "pc"

    it "#{label}: 未読があれば「ここから未読」へ移動し、読み進めた分だけ既読になり、最後まで読むと次は未読を出さない" do
      read_chats = long_chats(member, 12, "既読")
      read_up_to!(read_chats.last)
      unread = long_chats(member, 6, "未読")

      sign_in_via_business_form(me)
      instance_exec(&viewport)
      open_thread
      shot("thread_unread_divider_#{key}")

      expect(page).to have_css("[data-unread-divider]", text: "ここから未読")
      expect(fully_visible?("[data-unread-divider]")).to be true
      expect(fully_visible?("#post-project_chat-#{unread.first.id}")).to be true
      # 表示された最初の未読の分だけ進み、まだ表示していない最後の未読までは進まない。
      position = wait_for_read_position { |value| value >= unread.first.id }
      expect(position).to be >= unread.first.id
      expect(position).to be < unread.last.id

      # 一気に最後へ飛ぶと間の投稿は表示されないので、少しずつ読み進める。
      scroll_through_to_bottom
      expect(wait_for_read_position { |value| value == unread.last.id }).to eq unread.last.id

      open_thread
      expect(page).to have_no_css("[data-unread-divider]")
      expect(fully_visible?("#post-project_chat-#{unread.last.id}")).to be true
    end

    it "#{label}: 未読が無ければ最新の投稿へ移動し、入力欄に隠れない" do
      chats = long_chats(member, 15, "投稿")
      read_up_to!(chats.last)

      sign_in_via_business_form(me)
      instance_exec(&viewport)
      open_thread

      expect(page).to have_no_css("[data-unread-divider]")
      expect(fully_visible?("#post-project_chat-#{chats.last.id}")).to be true
      expect(scroll_y).to be > 0
    end
  end

  it "初めて開いた(既読の記録が無い)ときは過去の投稿を未読にせず最新へ移動し、その時点を始点として記録する" do
    chats = long_chats(member, 15, "投稿")

    sign_in_via_business_form(me)
    use_mobile_viewport
    open_thread

    expect(page).to have_no_css("[data-unread-divider]")
    expect(fully_visible?("#post-project_chat-#{chats.last.id}")).to be true
    expect(wait_for_read_position { |value| value.present? }).to eq chats.last.id

    # 次に開いたときに新しく増えた他人の投稿だけが未読になる。
    added = chat(member, "あとから増えた投稿")
    open_thread
    expect(page).to have_css("[data-unread-divider]")
    expect(page.find("[data-unread-divider] + li .ba-bubble")[:id]).to eq "post-project_chat-#{added.id}"
  end

  it "自分の投稿は未読にせず、投稿しても(送信後に自分の投稿へ移っても)上にある他人の未読は既読にしない" do
    read_chats = long_chats(member, 3, "既読")
    read_up_to!(read_chats.last)
    unread = long_chats(member, 12, "未読")
    mine = chat(me, "自分のあとの投稿")

    sign_in_via_business_form(me)
    use_mobile_viewport
    page.execute_script("window.localStorage.clear()")
    open_thread
    # 区切りは他人の未読の前(自分の投稿の前には出さない)。
    expect(page.find("[data-unread-divider] + li .ba-bubble")[:id]).to eq "post-project_chat-#{unread.first.id}"
    position_after_open = wait_for_read_position { |value| value >= unread.first.id }

    find("[data-thread-dock] .business-composer__textarea").set("送ります")
    click_button "送信"
    expect(page).to have_text("送信しました")
    settle
    sent = ProjectChat.order(:id).last
    expect(page).to have_current_path(/#post-project_chat-#{sent.id}\z/, url: true)
    expect(fully_visible?("#post-project_chat-#{sent.id}")).to be true
    sleep 1.5 # 既読の送信の間隔より長く待つ

    # 開いたときに表示した分より先へは、見ていない他人の未読を飛ばして進まない。
    expect(read_position).to be < unread.last.id
    expect(read_position).to eq position_after_open
    expect(mine.id).to be < sent.id
  end

  it "URL で投稿を指定して開いた(通知・返信の引用から)ときは、未読より指定の投稿を優先する" do
    read_chats = long_chats(member, 12, "既読")
    read_up_to!(read_chats.last)
    unread = long_chats(member, 6, "未読")
    specified = read_chats[2]

    sign_in_via_business_form(me)
    use_mobile_viewport
    open_thread(anchor: "post-project_chat-#{specified.id}")

    expect(fully_visible?("#post-project_chat-#{specified.id}")).to be true
    expect(page).to have_css("#post-project_chat-#{specified.id}.is-reply-highlighted")
    expect(fully_visible?("[data-unread-divider]")).to be false
    # 未読は表示していないので進めない。
    sleep 1.5
    expect(read_position).to be < unread.first.id
  end

  it "画像付きの投稿が上にあっても、読み込み後に区切りの位置がずれない" do
    long_chats(member, 3, "前置き")
    images = Array.new(4) do |i|
      record = ProjectChat.new(project: project, project_thread: thread_record, customer: member, content_format: :plain, body: "写真#{i + 1}")
      record.attachments.attach(io: File.open(fixtures.join("photo.png")), filename: "photo#{i}.png", content_type: "image/png")
      record.save!
      record
    end
    read_up_to!(images.last)
    unread = long_chats(member, 3, "未読")

    sign_in_via_business_form(me)
    use_mobile_viewport
    open_thread

    expect(page.evaluate_script("document.images.length")).to be >= 4
    expect(fully_visible?("[data-unread-divider]")).to be true
    expect(fully_visible?("#post-project_chat-#{unread.first.id}")).to be true
  end

  it "最初の移動の後は、利用者が読んでいる位置を、内容の変化(新着・再描画)で動かさない" do
    read_chats = long_chats(member, 12, "既読")
    read_up_to!(read_chats.last)
    long_chats(member, 3, "未読")

    sign_in_via_business_form(me)
    use_mobile_viewport
    open_thread

    user_scroll_to(200)
    page.execute_script(<<~JS)
      var li = document.createElement('li');
      li.style.height = '600px';
      document.querySelector('[data-thread-unread]').appendChild(li);
      window.dispatchEvent(new Event('resize'));
    JS
    sleep 0.8
    expect(scroll_y).to eq 200
  end

  it "タブが表示されていない間は既読を進めず、表示されたら進める" do
    read_chats = long_chats(member, 3, "既読")
    read_up_to!(read_chats.last)
    unread = long_chats(member, 2, "未読")

    sign_in_via_business_form(me)
    use_mobile_viewport
    script = page.driver.browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
      window.__testVisibility = 'hidden';
      Object.defineProperty(document, 'visibilityState', { configurable: true, get: function () { return window.__testVisibility; } });
    JS
    open_thread
    sleep 1.5
    expect(read_position).to eq read_chats.last.id

    page.execute_script("window.__testVisibility = 'visible'; document.dispatchEvent(new Event('visibilitychange'));")
    expect(wait_for_read_position { |value| value == unread.last.id }).to eq unread.last.id
  ensure
    page.driver.browser.execute_cdp("Page.removeScriptToEvaluateOnNewDocument", identifier: script["identifier"]) if script
  end

  it "未読がずっと前にあっても(投稿が多くても)、同じ画面に表示してそこへ移動する" do
    read_chats = long_chats(member, 3, "既読")
    read_up_to!(read_chats.last)
    unread = long_chats(member, 60, "未読")

    sign_in_via_business_form(me)
    use_mobile_viewport
    open_thread

    expect(page).to have_css(".ba-bubble", count: 63)
    expect(fully_visible?("#post-project_chat-#{unread.first.id}")).to be true
  end
end
