require "rails_helper"

RSpec.describe MailDeliverySuppressions::SenderRoute do
  let(:settings) { announcement_route_settings }

  def route(overrides = {})
    described_class.new(settings.merge(overrides))
  end

  describe "段階(ANNOUNCEMENT_MAIL_SENDER_SCOPE)" do
    it "未設定・空・不明な値は従来の Gmail のまま(どの案内にも適用しない)" do
      [nil, "", "  ", "all", "ANNOUNCEMENTS", "true"].each do |scope|
        expect(route("ANNOUNCEMENT_MAIL_SENDER_SCOPE" => scope).scope).to eq("gmail")
        expect(route("ANNOUNCEMENT_MAIL_SENDER_SCOPE" => scope).mail_options("bulk_mail")).to eq({})
        expect(route("ANNOUNCEMENT_MAIL_SENDER_SCOPE" => scope).mail_options("delivery_probe")).to eq({})
      end
    end

    it "probe は確認メールだけ、announcements は案内4種と確認メールに適用する" do
      probe = route("ANNOUNCEMENT_MAIL_SENDER_SCOPE" => "probe")
      expect(probe.applies?("delivery_probe")).to be(true)
      expect(MailDeliverySuppressions::KINDS.keys.map { |kind| probe.applies?(kind) }).to all(be(false))

      all = route("ANNOUNCEMENT_MAIL_SENDER_SCOPE" => "announcements")
      expect((MailDeliverySuppressions::KINDS.keys + ["delivery_probe"]).map { |kind| all.applies?(kind) }).to all(be(true))
    end
  end

  describe "#mail_options" do
    it "From を be-my-style.jp、Return-Path を専用受信箱にし、送信サーバーを XServer に切り替える(465 は TLS)" do
      options = route.mail_options("event_announcement")

      expect(options[:from]).to eq("BeMyStyle運営事務局 <info@be-my-style.jp>")
      expect(route.envelope_from("event_announcement")).to eq("bounce@be-my-style.jp")
      expect(route("ANNOUNCEMENT_MAIL_SENDER_SCOPE" => "probe").envelope_from("event_announcement")).to be_nil
      expect(route("ANNOUNCEMENT_SMTP_PASSWORD" => "").envelope_from("event_announcement")).to be_nil
      expect(options[:delivery_method_options]).to include(
        address: "sv00000.xserver.example", port: 465, domain: "be-my-style.jp", user_name: "info@be-my-style.jp",
        password: "dummy-smtp-password", authentication: :login, tls: true, ssl: true, enable_starttls: nil,
        openssl_verify_mode: "peer"
      )
    end

    it "587 は STARTTLS 必須、From のアドレスは be-my-style.jp の別アドレスにも変えられる" do
      options = route("ANNOUNCEMENT_SMTP_PORT" => "587", "ANNOUNCEMENT_MAIL_FROM_ADDRESS" => "news@be-my-style.jp")
                .mail_options("bulk_mail")

      expect(options[:from]).to eq("BeMyStyle運営事務局 <news@be-my-style.jp>")
      expect(options[:delivery_method_options]).to include(port: 587, tls: nil, ssl: nil, enable_starttls: true)
    end

    it "設定が欠けている・ドメイン違い・ポート不正なら Gmail のまま送り、キー名と理由だけをログに出す" do
      allow(Rails.logger).to receive(:warn)
      broken = route("ANNOUNCEMENT_SMTP_PASSWORD" => " ", "ANNOUNCEMENT_MAIL_RETURN_PATH" => "bounce@gmail.com",
                     "ANNOUNCEMENT_SMTP_PORT" => "abc")

      expect(broken.mail_options("bulk_mail")).to eq({})
      expect(broken.route_for("bulk_mail")).to eq("gmail")
      expect(broken.problems).to eq(["ANNOUNCEMENT_SMTP_PASSWORD(未設定)", "ANNOUNCEMENT_MAIL_RETURN_PATH(@be-my-style.jp 以外)",
                                     "ANNOUNCEMENT_SMTP_PORT(数値でない)"])
      expect(Rails.logger).to have_received(:warn).with(include("ANNOUNCEMENT_SMTP_PASSWORD", "kind=bulk_mail"))
      expect(Rails.logger).not_to have_received(:warn).with(include("gmail.com"))
    end

    it "Return-Path に別ドメインや複数アドレスを紛れ込ませられない" do
      ["bounce@be-my-style.jp.example.com", "a@be-my-style.jp,b@example.com", "<bounce@be-my-style.jp>", "bounce"].each do |value|
        expect(route("ANNOUNCEMENT_MAIL_RETURN_PATH" => value)).not_to be_ready
      end
    end
  end

  it "状態表示に値(ホスト・アカウント・パスワード・アドレス)を出さない" do
    summary = route("ANNOUNCEMENT_SMTP_PASSWORD" => "").summary

    expect(summary).to include("sender_scope=announcements", "sender_ready=false", "ANNOUNCEMENT_SMTP_PASSWORD")
    expect(summary).not_to include("sv00000", "info@be-my-style.jp", "bounce@be-my-style.jp")
  end
end
