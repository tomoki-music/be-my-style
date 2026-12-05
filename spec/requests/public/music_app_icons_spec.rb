require "rails_helper"

# 音楽側をホーム画面に追加したときのアイコン(iPhone: apple-touch-icon、Android: manifest)。
RSpec.describe "音楽側のホーム画面アイコン", type: :request do
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }

  def page
    Nokogiri::HTML(response.body)
  end

  it "ログインしなくても音楽側の manifest を返し、192px・512px のアイコンを指す" do
    get music_app_manifest_path

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq "application/manifest+json"
    manifest = JSON.parse(response.body)
    expect(manifest).to include("name" => "BeMyStyle", "short_name" => "BeMyStyle")
    expect(manifest).to include("display" => "standalone")
    expect(manifest).not_to include("start_url", "scope")
    expect(manifest["icons"].map { |icon| icon["sizes"] }).to eq %w[192x192 512x512]
    expect(manifest["icons"].map { |icon| icon["src"] }).to all(include("music/bemystyle-app-icon-"))
  end

  it "音楽側のトップ・ログイン画面・ログイン後のトップは音楽側のアイコンを、NAKAMA の画面は NAKAMA のアイコンを読み込む" do
    [root_path, new_customer_session_path].each do |path|
      get path
      expect(page.at_css('link[rel="apple-touch-icon"]')["href"]).to include("music/bemystyle-apple-touch-icon")
      expect(page.at_css('link[rel="manifest"]')["href"]).to eq music_app_manifest_path
      expect(page.at_css('link[rel="shortcut icon"]')["href"]).to include("music/bemystyle-favicon")
      expect(page.at_css('link[rel="icon"][type="image/png"]')["href"]).to include("music/bemystyle-favicon-32")
    end

    customer = create(:customer, domain_name: "music")
    sign_in customer
    get root_path
    expect(response).to have_http_status(:ok)
    expect(page.at_css('link[rel="apple-touch-icon"]')["href"]).to include("music/bemystyle-apple-touch-icon")
    expect(page.at_css('link[rel="shortcut icon"]')["href"]).to include("music/bemystyle-favicon")
    logo_link = page.at_css(".top-message-link")
    expect(logo_link["href"]).to eq public_homes_top_path
    expect(logo_link.at_css("img.top-message-image")["src"]).to include("music/bemystyle-header-logo")
    expect(response.body).not_to include("mmm")
    sign_out customer

    get business_root_path
    expect(page.at_css('link[rel="apple-touch-icon"]')["href"]).to include("business/nakama-apple-touch-icon")
    expect(page.at_css('link[rel="manifest"]')["href"]).to eq business_app_manifest_path
    expect(response.body).not_to include("bemystyle-apple-touch-icon", "bemystyle-app-icon-", "bemystyle-favicon")
  end
end
