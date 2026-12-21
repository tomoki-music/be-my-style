require "rails_helper"

RSpec.describe BusinessMail::SenderConfig do
  let(:complete_env) do
    {
      "BUSINESS_MAIL_SENDER_ENABLED" => "true",
      "BUSINESS_SMTP_ADDRESS" => "sv00000.xserver.jp",
      "BUSINESS_SMTP_USER_NAME" => "info@be-my-style.jp",
      "BUSINESS_SMTP_PASSWORD" => "dummy-password"
    }
  end

  describe ".mail_options" do
    it "有効化フラグが無ければ従来どおり(空)になること" do
      expect(described_class.mail_options(complete_env.except("BUSINESS_MAIL_SENDER_ENABLED"))).to eq({})
    end

    it "有効化フラグが \"true\" 以外なら従来どおりになること" do
      %w[1 TRUE yes].each do |flag|
        expect(described_class.mail_options(complete_env.merge("BUSINESS_MAIL_SENDER_ENABLED" => flag))).to eq({})
      end
    end

    it "設定がそろっていれば From を info@be-my-style.jp にし、465番は接続開始時から TLS にすること" do
      options = described_class.mail_options(complete_env)

      expect(options[:from]).to eq("NAKAMA運営事務局 <info@be-my-style.jp>")
      expect(options[:delivery_method_options]).to include(
        address: "sv00000.xserver.jp",
        port: 465,
        domain: "be-my-style.jp",
        user_name: "info@be-my-style.jp",
        password: "dummy-password",
        authentication: :login,
        tls: true,
        ssl: true,
        enable_starttls: nil,
        enable_starttls_auto: nil,
        openssl_verify_mode: "peer"
      )
    end

    it "587番を指定したときは STARTTLS を必須にすること" do
      options = described_class.mail_options(complete_env.merge("BUSINESS_SMTP_PORT" => "587"))

      expect(options[:delivery_method_options]).to include(
        port: 587, tls: nil, ssl: nil, enable_starttls: true, enable_starttls_auto: nil
      )
    end

    it "ポートが数値でなければ 465 を使うこと" do
      options = described_class.mail_options(complete_env.merge("BUSINESS_SMTP_PORT" => "abc"))

      expect(options[:delivery_method_options]).to include(port: 465, tls: true)
    end

    it "必須設定が空文字・空白だけなら従来どおりにし、欠けたキー名だけをログに出すこと" do
      env = complete_env.merge("BUSINESS_SMTP_PASSWORD" => "", "BUSINESS_SMTP_ADDRESS" => "  ")
      allow(Rails.logger).to receive(:warn)

      expect(described_class.mail_options(env)).to eq({})
      expect(Rails.logger).to have_received(:warn).with(
        "[BusinessMail::SenderConfig] 設定不足のため従来の送信経路を使用 missing=BUSINESS_SMTP_ADDRESS,BUSINESS_SMTP_PASSWORD"
      )
    end

    context "NAKAMA 専用の設定" do
      let(:nakama_env) do
        complete_env.merge(
          "NAKAMA_MAIL_SENDER_ENABLED" => "true",
          "NAKAMA_SMTP_ADDRESS" => "sv11111.xserver.jp",
          "NAKAMA_SMTP_PORT" => "587",
          "NAKAMA_SMTP_USER_NAME" => "nakama@be-my-style.jp",
          "NAKAMA_SMTP_PASSWORD" => "nakama-dummy"
        )
      end

      it "そろっていれば nakama@be-my-style.jp を From・Reply-To にし、専用の SMTP 認証を使うこと" do
        options = described_class.mail_options(nakama_env)

        expect(options[:from]).to eq("NAKAMA運営事務局 <nakama@be-my-style.jp>")
        expect(options[:reply_to]).to eq("NAKAMA運営事務局 <nakama@be-my-style.jp>")
        expect(options[:delivery_method_options]).to include(
          address: "sv11111.xserver.jp", port: 587, user_name: "nakama@be-my-style.jp",
          password: "nakama-dummy", enable_starttls: true
        )
      end

      it "有効化フラグが \"true\" でなければ従来の設定(info@be-my-style.jp)のままであること" do
        options = described_class.mail_options(nakama_env.merge("NAKAMA_MAIL_SENDER_ENABLED" => "1"))

        expect(options[:from]).to eq("NAKAMA運営事務局 <info@be-my-style.jp>")
        expect(options).not_to have_key(:reply_to)
      end

      it "設定が欠けていれば従来の設定へ戻さずエラーにし、キー名だけをログに出すこと" do
        logged = []
        allow(Rails.logger).to receive(:error) { |message| logged << message }

        expect { described_class.mail_options(nakama_env.merge("NAKAMA_SMTP_PASSWORD" => " ")) }
          .to raise_error(described_class::MisconfiguredError, /missing=NAKAMA_SMTP_PASSWORD/)
        expect(logged.join).to include("missing=NAKAMA_SMTP_PASSWORD")
        expect(logged.join).not_to include("sv11111")
        expect(logged.join).not_to include("nakama@be-my-style.jp")
      end

      it "音楽側が使う BUSINESS_SMTP_* の設定(new(env))は変わらないこと" do
        expect(described_class.new(nakama_env).smtp_settings).to include(
          address: "sv00000.xserver.jp", user_name: "info@be-my-style.jp"
        )
      end
    end

    it "ログに設定値(ユーザー名など)を含めないこと" do
      env = complete_env.except("BUSINESS_SMTP_PASSWORD")
      logged = []
      allow(Rails.logger).to receive(:warn) { |message| logged << message }

      described_class.mail_options(env)

      expect(logged.join).not_to include("info@be-my-style.jp")
      expect(logged.join).not_to include("sv00000")
    end
  end
end
