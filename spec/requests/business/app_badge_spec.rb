require "rails_helper"

# ホーム画面に追加した NAKAMA のアイコンの未読バッジ: Web アプリの設定(manifest)と、画面から渡す未読件数。
RSpec.describe "NAKAMA のホーム画面アイコンの未読バッジ", type: :request do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:me) { create(:customer, name: "受け取る人", domain_name: "business", confirm_mail: true) }
  let(:other) { create(:customer, name: "相手", domain_name: "business") }

  def page
    Nokogiri::HTML(response.body)
  end

  def body_badge
    page.at_css("body")["data-nakama-app-badge"]
  end

  def bell_count
    page.at_css(".ba-sidenav .ba-nav-badge")&.text.to_i
  end

  def notify!(hidden_in_app: false)
    Notification.create!(visitor: other, visited: me, action: "follow", hidden_in_app: hidden_in_app)
  end

  describe "manifest" do
    it "ログインしなくても NAKAMA の Web アプリの設定を返し、範囲は /business に限る" do
      get business_app_manifest_path

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq "application/manifest+json"
      manifest = JSON.parse(response.body)
      expect(manifest).to include(
        "name" => "NAKAMA", "short_name" => "NAKAMA", "start_url" => "/business", "scope" => "/business",
        "id" => "/business", "display" => "standalone"
      )
      expect(manifest["icons"].map { |icon| icon["sizes"] }).to eq %w[192x192 512x512]
      expect(manifest["icons"].map { |icon| icon["src"] }).to all(include("nakama-app-icon-"))
    end

    it "NAKAMA の画面だけが manifest を読み込み、音楽側の画面は読み込まない" do
      sign_in me
      get business_root_path
      expect(page.at_css('link[rel="manifest"]')["href"]).to eq business_app_manifest_path
      expect(page.at_css('meta[name="apple-mobile-web-app-title"]')["content"]).to eq "NAKAMA"

      sign_out me
      get new_business_customer_session_path
      expect(page.at_css('link[rel="manifest"]')).to be_present

      get new_customer_session_path
      expect(page.at_css('link[rel="manifest"]')).to be_nil
      expect(page.at_css("body")["data-nakama-app-badge"]).to be_nil
    end
  end

  describe "画面から渡す未読件数" do
    before { sign_in me }

    it "通知ベルと同じ件数を渡し、通知一覧を開いて既読になると 0 になる" do
      2.times { notify! }
      notify!(hidden_in_app: true) # 画面内の通知をオフにしていた間の通知はベルにもバッジにも数えない

      get business_root_path
      expect(body_badge).to eq "2"
      expect(bell_count).to eq 2
      expect(page.at_css("body")["data-nakama-app-badge-url"]).to eq unread_count_business_notifications_path

      get business_notifications_path
      expect(body_badge).to eq "0"
      expect(bell_count).to eq 0
    end

    it "未読件数の API は通知ベルと同じ件数を返し、既読にはしない" do
      notify!
      notify!(hidden_in_app: true)

      get unread_count_business_notifications_path, headers: { "Accept" => "application/json" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to eq("count" => 1)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(me.passive_notifications.where(checked: false).count).to eq 2
    end
  end

  it "通知設定の「この端末への通知」欄は、JavaScript が動くまでは使えない旨だけを出し、ボタンは隠しておく" do
    sign_in me
    get business_notification_setting_path

    section = page.at_css("[data-app-badge-permission]")
    expect(section).to be_present
    expect(section.text).to include("この端末・ブラウザでは使えません")
    expect(section.css("button").map { |button| button["hidden"] }).to all(eq(""))
    expect(section.ancestors("form")).to be_empty
  end

  it "閲覧できないプライベートのプロジェクトの通知は、アイコンの未読数(画面・API)に数えない。通知ベルの件数は変えない" do
    owner = create(:customer, domain_name: "business")
    community = create(:community, owner: owner, domain: business_domain)
    secret = Project.create!(community: community, customer: owner, title: "ひみつ企画", visibility: :private)
    notify!
    Notification.create!(visitor: other, visited: me, action: "project_joined", project: secret, community: community)
    sign_in me

    get business_root_path
    expect(body_badge).to eq "1"
    expect(bell_count).to eq 2

    get unread_count_business_notifications_path, headers: { "Accept" => "application/json" }
    expect(JSON.parse(response.body)).to eq("count" => 1)
  end

  describe "ログアウト・アカウント切替" do
    it "ログアウト後の NAKAMA の画面は 0 を渡してバッジを消し、件数を取り直す URL も渡さない" do
      notify!
      sign_in me
      get business_root_path
      expect(body_badge).to eq "1"

      sign_out me
      get new_business_customer_session_path
      expect(body_badge).to eq "0"
      expect(page.at_css("body")["data-nakama-app-badge-url"]).to be_nil
    end

    it "別のアカウントでログインすると、そのアカウントの件数になる" do
      notify!
      sign_in other
      get business_root_path
      expect(body_badge).to eq "0"
    end

    it "未読件数の API はログインしていないと件数を返さない" do
      get unread_count_business_notifications_path, headers: { "Accept" => "application/json" }
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
