require "rails_helper"

# 音楽側の登録・再送・パスワード再設定の画面から送る Devise のメールだけを、音楽側の送信元(info@be-my-style.jp + XServer)にする。
# 学習・歌声・NAKAMA の画面から送るメールは、この切り替えに関係なく従来どおり。
RSpec.describe "音楽側の画面から送る Devise のメールの送信元", type: :request do
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }
  let(:member) { create(:customer, confirm_mail: true) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    {
      "MUSIC_MAIL_SENDER_ENABLED" => "true",
      "BUSINESS_SMTP_ADDRESS" => "sv00000.xserver.jp",
      "BUSINESS_SMTP_USER_NAME" => "info@be-my-style.jp",
      "BUSINESS_SMTP_PASSWORD" => "dummy-password"
    }.each { |key, value| allow(ENV).to receive(:[]).with(key).and_return(value) }
    ActionMailer::Base.deliveries.clear
  end

  def last_mail
    ActionMailer::Base.deliveries.last
  end

  it "音楽側のパスワード再設定メールは BeMyStyle運営事務局 <info@be-my-style.jp> から XServer で送る" do
    post customer_password_path, params: { customer: { email: member.email } }

    expect(last_mail[:from].display_names).to eq(["BeMyStyle運営事務局"])
    expect(last_mail.from).to eq(["info@be-my-style.jp"])
    expect(last_mail.reply_to).to eq(["info@be-my-style.jp"])
    expect(last_mail.delivery_method.settings[:address]).to eq("sv00000.xserver.jp")
  end

  it "音楽側の新規登録の確認メールも info@be-my-style.jp から XServer で送る" do
    post customer_registration_path, params: {
      customer: { email: "new-music@example.com", password: "password", password_confirmation: "password", name: "新しい人" }
    }

    expect(last_mail.to).to eq(["new-music@example.com"])
    expect(last_mail.from).to eq(["info@be-my-style.jp"])
    expect(last_mail.delivery_method.settings[:address]).to eq("sv00000.xserver.jp")
  end

  it "学習・歌声の画面からのパスワード再設定は従来の送信元・経路のまま" do
    [learning_customer_password_path, singing_customer_password_path].each do |path|
      ActionMailer::Base.deliveries.clear
      post path, params: { customer: { email: member.email } }
      expect(last_mail).to be_present, path

      expect(last_mail.from).not_to include("info@be-my-style.jp"), path
      expect(last_mail.delivery_method.settings[:address]).not_to eq("sv00000.xserver.jp"), path
    end
  end
end
