# ビジネス(NAKAMA)通知メールだけを XServer SMTP 経由で送るための設定。
#
# - NAKAMA 専用: NAKAMA_MAIL_SENDER_ENABLED="true"(厳密一致)で NAKAMA_SMTP_* がそろえば、
#   nakama@be-my-style.jp(From・Reply-To)+ NAKAMA 専用の SMTP 認証で送る。これを最優先する。
#   有効化しているのに NAKAMA_SMTP_* が欠けていれば MisconfiguredError で送信を失敗させる
#   (MusicMail::SenderConfig と同じ方針。info@ や個人の Gmail へは黙って戻さない)。
# - 上記が無効のときは従来どおり BUSINESS_MAIL_SENDER_ENABLED + BUSINESS_SMTP_*(info@be-my-style.jp)。
#   BUSINESS_SMTP_* は音楽側(MusicMail::SenderConfig)も共用するため、NAKAMA 専用へ移した後も残す。
#
# - 共通の ActionMailer 設定(Gmail SMTP)・歌声/学習のメールには触れない。音楽側は MusicMail::SenderConfig が
#   同じ SMTP 設定(BUSINESS_SMTP_*)を別のスイッチ(MUSIC_MAIL_SENDER_ENABLED)で使う。
#   NAKAMA のメール(CustomerMailer のビジネス通知・スレッド投稿/メンション・個別メッセージ・NAKAMA の画面から送る
#   Devise のメール)だけが headers を mail に渡す。NAKAMA のメールを新しく足すときも headers を使う。
# - BUSINESS_MAIL_SENDER_ENABLED="true"(厳密一致)で、SMTP 設定が全部そろったときだけ切り替える。
#   From と送信サーバーは必ず同時に切り替える(Gmail 経由で From だけ変えると SPF/DMARC で失敗するため)。
# - 有効化していても設定が欠けていれば従来の送信経路のまま送る(通知を止めない)。欠けたキー名だけをログに出す。
# - ENV は送信時(ジョブ実行時)に読む。本番はジョブが Puma 内で動くため、変更後は Puma の再起動が必要。
module BusinessMail
  class SenderConfig
    class MisconfiguredError < StandardError; end

    ENABLED_KEY = "BUSINESS_MAIL_SENDER_ENABLED".freeze
    ADDRESS_KEY = "BUSINESS_SMTP_ADDRESS".freeze
    PORT_KEY = "BUSINESS_SMTP_PORT".freeze
    USER_NAME_KEY = "BUSINESS_SMTP_USER_NAME".freeze
    PASSWORD_KEY = "BUSINESS_SMTP_PASSWORD".freeze

    FROM_ADDRESS = "info@be-my-style.jp".freeze
    FROM = MailFrom.business(FROM_ADDRESS).freeze
    BUSINESS_KEYS = { address: ADDRESS_KEY, port: PORT_KEY, user_name: USER_NAME_KEY, password: PASSWORD_KEY }.freeze

    NAKAMA_ENABLED_KEY = "NAKAMA_MAIL_SENDER_ENABLED".freeze
    NAKAMA_KEYS = {
      address: "NAKAMA_SMTP_ADDRESS",
      port: "NAKAMA_SMTP_PORT",
      user_name: "NAKAMA_SMTP_USER_NAME",
      password: "NAKAMA_SMTP_PASSWORD"
    }.freeze
    NAKAMA_FROM_ADDRESS = "nakama@be-my-style.jp".freeze
    NAKAMA_FROM = MailFrom.business(NAKAMA_FROM_ADDRESS).freeze
    HELO_DOMAIN = "be-my-style.jp".freeze
    DEFAULT_PORT = 465
    LOG_TAG = "[BusinessMail::SenderConfig]".freeze

    def self.mail_options(env = ENV)
      nakama_mail_options(env) || new(env).mail_options
    end

    # NAKAMA 専用の送信元。無効なら nil を返し、従来の設定(BUSINESS_*)で判断させる。
    def self.nakama_mail_options(env)
      return nil unless env[NAKAMA_ENABLED_KEY] == "true"

      config = new(env, NAKAMA_KEYS)
      missing = config.missing_keys
      if missing.any?
        # キー名だけを出す(値は出さない)。
        message = "#{LOG_TAG} NAKAMA 専用が有効化されていますが SMTP 設定が不足しているため送信しません missing=#{missing.join(',')}"
        Rails.logger.error(message)
        raise MisconfiguredError, message
      end

      { from: NAKAMA_FROM, reply_to: NAKAMA_FROM, delivery_method_options: config.smtp_settings }
    end

    # NAKAMA のメールの From と送信経路。NAKAMA 専用が有効なら nakama@、従来の設定が有効なら info@ + XServer、
    # 無効時・設定不足時は表示名だけ NAKAMA にして、アドレス(fallback_address)と経路は従来のまま。
    def self.headers(fallback_address = MailFrom::LEGACY_ADDRESS, env = ENV)
      { from: MailFrom.business(fallback_address) }.merge(mail_options(env))
    end

    def initialize(env, keys = BUSINESS_KEYS)
      @env = env
      @keys = keys
    end

    # mail(...) に merge するオプション。無効時は {} を返し、従来どおりの From・送信経路になる。
    def mail_options
      return {} unless enabled?

      missing = missing_keys
      if missing.any?
        Rails.logger.warn("#{LOG_TAG} 設定不足のため従来の送信経路を使用 missing=#{missing.join(',')}")
        return {}
      end

      { from: FROM, delivery_method_options: smtp_settings }
    end

    # 音楽側の通知(MusicMail::SenderConfig)は既定の BUSINESS_SMTP_*(info@be-my-style.jp)の認証情報を使う。
    def missing_keys
      @keys.values_at(:address, :user_name, :password).select { |key| value(key).nil? }
    end

    # delivery_method_options は共通の smtp_settings(Gmail)に上書き merge されるため、
    # Gmail 側の値が残らないよう全キーを明示する。
    def smtp_settings
      port = smtp_port
      implicit_tls = port == 465
      {
        address: value(@keys[:address]),
        port: port,
        domain: HELO_DOMAIN,
        user_name: value(@keys[:user_name]),
        password: value(@keys[:password]),
        authentication: :login,
        # 465 は接続開始時から TLS、それ以外は STARTTLS を必須にする。
        # mail gem は tls/ssl が nil 以外だと STARTTLS 設定を見ないため、STARTTLS 側では nil にする。
        tls: implicit_tls ? true : nil,
        ssl: implicit_tls ? true : nil,
        enable_starttls: implicit_tls ? nil : true,
        enable_starttls_auto: nil,
        # 共通設定(Gmail)の openssl_verify_mode: 'none' を引き継がず、証明書を検証する。
        openssl_verify_mode: "peer"
      }
    end

    private

    def enabled?
      @env[ENABLED_KEY] == "true"
    end

    def smtp_port
      raw = value(@keys[:port])
      return DEFAULT_PORT if raw.nil?

      Integer(raw, 10)
    rescue ArgumentError
      DEFAULT_PORT
    end

    # systemd の `Environment=KEY=` は空文字になるため、空白のみも未設定として扱う。
    def value(key)
      raw = @env[key].to_s.strip
      raw.empty? ? nil : raw
    end
  end
end
