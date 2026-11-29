require "rails_helper"

# NAKAMA の新規登録・確認メール・再送・パスワード再設定では NAKAMA の案内を出し、
# 音楽側の登録・再送・再設定では従来どおり BeMyStyle(音楽)の案内を出す。
RSpec.describe "NAKAMA の登録・認証メールと画面の表記", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }

  let(:music_wording) { ["BeMyStyleに登録", "音楽", "🎵", "🎸", "/customers/"] }

  before { ActionMailer::Base.deliveries.clear }

  def last_mail
    ActionMailer::Base.deliveries.last
  end

  def body_of(mail)
    mail.body.decoded
  end

  def register(path, email)
    post path, params: {
      customer: { email: email, password: "password", password_confirmation: "password", name: "新しい人" }
    }
    Customer.find_by!(email: email)
  end

  def redirected_path(client)
    expect(client.response).to have_http_status(:found)
    URI.parse(client.response.location).path
  end

  describe "NAKAMA の新規登録" do
    it "確認メールは件名・差出人表示名・本文・リンク先が NAKAMA 向けで、音楽の案内を含まない" do
      register(business_customer_registration_path, "nakama-signup@example.com")
      expect(response).to redirect_to(new_business_customer_session_path)

      mail = last_mail
      expect(mail.to).to eq ["nakama-signup@example.com"]
      expect(mail.subject).to eq "【NAKAMA】メールアドレスの確認"
      expect(mail[:from].display_names).to eq ["NAKAMA運営事務局"]
      # 送信元アドレスは共通設定(Devise.mailer_sender)のまま。
      expect(mail.from).to eq [Mail::Address.new(Devise.mailer_sender).address]
      expect(body_of(mail)).to include("新しい人様", "NAKAMA（ビジネスコミュニティ）にご登録いただき", "メールアドレスを確認する", "有効期限は24時間", "NAKAMA運営事務局")
      expect(body_of(mail)).not_to include(*music_wording)
      expect(devise_mail_link_path(mail)).to start_with("#{business_customer_confirmation_path}?confirmation_token=")
      expect(mail.header["brand"]).to be_nil
    end

    it "登録直後のログイン画面・入力エラーの画面は NAKAMA の表記で、音楽向けの説明を出さない" do
      register(business_customer_registration_path, "nakama-verify@example.com")
      follow_redirect!
      expect(response.body).to include("本人確認用のメールを送信しました", "確認メールが届かない方はこちら", "<title>ログイン｜NAKAMA</title>")
      expect(response.body).not_to include("音楽人", "domain-auth__logo'>BeMyStyle")

      post business_customer_registration_path, params: { customer: { email: "", password: "a", password_confirmation: "b", name: "" } }
      expect(response.body).to include("domain-auth__errors", "<title>新規登録｜NAKAMA</title>", "domain-auth__logo'>NAKAMA")
      expect(response.body).not_to include("音楽人", "domain-auth__logo'>BeMyStyle")
    end

    it "メールのリンクを別のブラウザで開くと確認が完了し、NAKAMA へ進む(オンボーディング → Business ホーム)" do
      newcomer = register(business_customer_registration_path, "nakama-other-browser@example.com")

      other_browser = open_session
      other_browser.get devise_mail_link_path
      expect(newcomer.reload.confirmed?).to be true
      expect(redirected_path(other_browser)).to eq business_root_path
    end

    it "使用済みのリンクを開くと、確認済みであることを NAKAMA の画面で案内する" do
      register(business_customer_registration_path, "nakama-used@example.com")
      link = devise_mail_link_path
      get link
      delete destroy_customer_session_path

      get link
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("このメールアドレスは確認済みです。ログインしてご利用ください。", "<title>確認メールの再送｜NAKAMA</title>", "ログインはこちら")
      expect(response.body).not_to include("音楽人", "パスワード確認用トークン")
    end

    it "期限切れのリンクを開くと再送フォームを出し、再送したメールも NAKAMA 向けで、新しいリンクで確認できる" do
      newcomer = register(business_customer_registration_path, "nakama-expired@example.com")
      old_link = devise_mail_link_path

      travel_to((Devise.confirm_within + 1.hour).from_now) do
        get old_link
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("確認用リンクの有効期限が切れています", "確認メールを再送する", "nakama-expired@example.com")
        expect(newcomer.reload.confirmed?).to be false

        post business_customer_confirmation_path, params: { customer: { email: "nakama-expired@example.com" } }
        expect(response).to redirect_to(new_business_customer_session_path)

        mail = last_mail
        expect(mail.subject).to eq "【NAKAMA】メールアドレスの確認"
        expect(mail[:from].display_names).to eq ["NAKAMA運営事務局"]
        expect(body_of(mail)).not_to include(*music_wording)

        open_session.get devise_mail_link_path(mail)
        expect(newcomer.reload.confirmed?).to be true
      end
    end

    it "無効なリンクは仕組みの名前を出さずに案内する" do
      get business_customer_confirmation_path(confirmation_token: "not-a-real-token")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("確認用リンクが無効です")
      expect(response.body).not_to include("パスワード確認用トークン", "音楽人")
    end

    it "再送画面は NAKAMA の表記で、ログイン画面から辿れる" do
      get new_business_customer_session_path
      expect(response.body).to include(new_business_customer_confirmation_path)

      get new_business_customer_confirmation_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("確認メールの再送", "domain-auth__logo'>NAKAMA")
    end
  end

  describe "NAKAMA のパスワード再設定" do
    let!(:member) { create(:customer, domain_name: "business", name: "再設定する人", confirmed_at: Time.current, onboarding_done: true) }

    it "メール・リンク先の画面・再設定後の行き先が NAKAMA 向け" do
      post business_customer_password_path, params: { customer: { email: member.email } }
      expect(response).to redirect_to(new_business_customer_session_path)

      mail = last_mail
      expect(mail.subject).to eq "【NAKAMA】パスワードの再設定"
      expect(mail[:from].display_names).to eq ["NAKAMA運営事務局"]
      expect(body_of(mail)).to include("再設定する人様", "パスワードを再設定する", "有効期限は6時間")
      expect(body_of(mail)).not_to include(*music_wording)

      link = devise_mail_link_path(mail)
      expect(link).to start_with("#{edit_business_customer_password_path}?reset_password_token=")

      other_browser = open_session
      other_browser.get link
      expect(other_browser.response).to have_http_status(:ok)
      expect(other_browser.response.body).to include("新しいパスワードの登録", "domain-auth__logo'>NAKAMA", "<title>新しいパスワードの登録｜NAKAMA</title>")

      token = Rack::Utils.parse_query(URI.parse(link).query)["reset_password_token"]
      other_browser.put business_customer_password_path, params: {
        customer: { reset_password_token: token, password: "newpassword", password_confirmation: "newpassword" }
      }
      expect(redirected_path(other_browser)).to eq business_root_path
      expect(member.reload.valid_password?("newpassword")).to be true
    end

    it "無効な再設定リンクで送ると、NAKAMA の画面で案内する" do
      put business_customer_password_path, params: {
        customer: { reset_password_token: "invalid", password: "newpassword", password_confirmation: "newpassword" }
      }
      expect(response.body).to include("再設定用リンクが無効です", "domain-auth__logo'>NAKAMA")
    end
  end

  describe "音楽側は従来どおり" do
    it "音楽の新規登録の確認メールは BeMyStyle の案内で、リンク先も音楽側" do
      register(customer_registration_path, "music-signup@example.com")

      mail = last_mail
      expect(mail.subject).to eq "メールアドレス確認メール"
      expect(mail[:from].display_names.compact).to be_empty
      expect(body_of(mail)).to include("BeMyStyleに登録ありがとうございます")
      expect(body_of(mail)).not_to include("NAKAMA")
      expect(devise_mail_link_path(mail)).to start_with("#{customer_confirmation_path}?confirmation_token=")
    end

    it "音楽側の再送・パスワード再設定のメールは BeMyStyle の案内のまま" do
      unconfirmed = register(customer_registration_path, "music-resend@example.com")
      post customer_confirmation_path, params: { customer: { email: unconfirmed.email } }
      expect(last_mail.subject).to eq "メールアドレス確認メール"
      expect(body_of(last_mail)).not_to include("NAKAMA")

      member = create(:customer, domain_name: "music", confirmed_at: Time.current, onboarding_done: true)
      post customer_password_path, params: { customer: { email: member.email } }
      expect(last_mail.subject).to eq "パスワードの再設定について"
      expect(body_of(last_mail)).not_to include("NAKAMA")
      expect(devise_mail_link_path).to start_with("#{edit_customer_password_path}?")
    end

    it "NAKAMA の会員でも、音楽側の画面から送ったメールは音楽側の案内になる(会員の所属では決めない)" do
      member = create(:customer, domain_name: "business", confirmed_at: Time.current, onboarding_done: true)
      post customer_password_path, params: { customer: { email: member.email } }
      expect(last_mail.subject).to eq "パスワードの再設定について"
    end
  end
end
