require "rails_helper"

# 音楽側のホーム画面アイコンの未読バッジに渡す件数(通知ベルと同じ・NAKAMA の件数と混ぜない)。
RSpec.describe "音楽側の未読バッジの件数", type: :request do
  let(:customer) { FactoryBot.create(:customer, name: "受け取る人") }
  let(:other) { FactoryBot.create(:customer, name: "送った人") }

  def badge_attr(body)
    Nokogiri::HTML(body).at_css("body")
  end

  before do
    Domain.find_or_create_by!(name: "business")
    # 音楽側の通知 2 件(follow は両ドメイン共通)と、NAKAMA だけの通知 1 件。
    Notification.create!(visitor: other, visited: customer, action: "chat")
    Notification.create!(visitor: other, visited: customer, action: "follow")
    Notification.create!(visitor: other, visited: customer, action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION)
  end

  it "通知ベル・body の値・未読数 API は、NAKAMA だけの通知を除いた同じ件数になる" do
    sign_in customer
    get public_events_path

    body = badge_attr(response.body)
    expect(body["data-music-app-badge"]).to eq "2"
    expect(body["data-music-app-badge-url"]).to eq unread_count_public_notifications_path
    expect(body["data-music-app-badge-owner"]).to eq customer.id.to_s
    expect(body["data-nakama-app-badge"]).to be_nil
    expect(Nokogiri::HTML(response.body).css(".count-circle").map { |node| node.text.strip }.uniq).to eq ["2"]

    get unread_count_public_notifications_path, headers: { "Accept" => "application/json" }
    expect(response.parsed_body).to eq("count" => 2)
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "音楽側の通知一覧は音楽側の通知だけを既読にし、NAKAMA の未読は残す" do
    sign_in customer
    get public_notifications_path
    expect(response.body).to include("アイコンに未読件数を表示")
    expect(badge_attr(response.body)["data-music-app-badge"]).to eq "0"

    get unread_count_public_notifications_path, headers: { "Accept" => "application/json" }
    expect(response.parsed_body).to eq("count" => 0)
    expect(Business::UnreadNotificationCount.call(customer)).to eq 1
    expect(customer.passive_notifications.find_by(action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION).checked).to be false
  end

  it "音楽側の未読が10件を超えるときは、一覧を開いた後のベル・body の値・未読数 API が残りの未読件数で一致する" do
    10.times { Notification.create!(visitor: other, visited: customer, action: "chat") }
    sign_in customer
    get public_notifications_path

    remaining = customer.passive_notifications.for_music.where(checked: false).count
    expect(remaining).to eq 2
    expect(badge_attr(response.body)["data-music-app-badge"]).to eq remaining.to_s
    expect(Nokogiri::HTML(response.body).css(".count-circle").map { |node| node.text.strip }.uniq).to eq [remaining.to_s]

    get unread_count_public_notifications_path, headers: { "Accept" => "application/json" }
    expect(response.parsed_body).to eq("count" => remaining)
    expect(customer.passive_notifications.find_by(action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION).checked).to be false
  end

  it "ログアウト中は 0 を渡して取り直し用 URL を渡さず、未読数 API は 0 件を返す" do
    get new_customer_session_path

    body = badge_attr(response.body)
    expect(body["data-music-app-badge"]).to eq "0"
    expect(body["data-music-app-badge-url"]).to be_nil
    expect(body["data-music-app-badge-owner"]).to be_nil

    get unread_count_public_notifications_path, headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("count" => 0)
  end

  it "別のアカウントでログインし直すと、その会員の件数になる" do
    sign_in customer
    get public_events_path
    expect(badge_attr(response.body)["data-music-app-badge"]).to eq "2"
    sign_out customer

    sign_in other
    get public_events_path
    expect(badge_attr(response.body)["data-music-app-badge"]).to eq "0"
    expect(badge_attr(response.body)["data-music-app-badge-owner"]).to eq other.id.to_s
  end

  it "マイページ(自分のときだけ)と通知一覧に「ホーム画面アイコンに未読件数を表示」を出し、マイページを開いても既読にしない" do
    sign_in customer
    get public_customer_path(customer)
    expect(response.body).to include("ホーム画面アイコンに未読件数を表示", "iPhoneで表示を許可する")
    expect(customer.passive_notifications.where(checked: false).count).to eq 3

    get public_customer_path(other)
    expect(response.body).not_to include("ホーム画面アイコンに未読件数を表示")

    get public_notifications_path
    expect(response.body).to include("ホーム画面アイコンに未読件数を表示")
  end

  it "NAKAMA の画面には音楽側の件数を渡さない" do
    nakama = FactoryBot.create(:customer, name: "NAKAMA会員", domain_name: "business", onboarding_done: true)
    Notification.create!(visitor: other, visited: nakama, action: "chat")
    sign_in nakama
    get business_notifications_path

    body = badge_attr(response.body)
    expect(body["data-music-app-badge"]).to be_nil
    expect(body["data-nakama-app-badge"]).to be_present
  end
end
