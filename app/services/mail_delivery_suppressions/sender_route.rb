# 案内メール(track_announcement_mail を呼ぶメール)の送信経路。配送通知を専用受信箱に戻すため、
# 対象のメールだけを XServer SMTP から送り、エンベロープ送信者(Return-Path)を専用受信箱にする。
#
# - ANNOUNCEMENT_MAIL_SENDER_SCOPE で段階的に切り替える(既定は従来の Gmail 経路):
#     未設定・その他 … すべて Gmail
#     probe          … 配送確認メール(運営用)だけ XServer
#     announcements  … 案内4種と配送確認メールを XServer
# - 認証・パスワード再設定・NAKAMA・その他の通知は、この設定に関係なく従来の経路のまま。
# - From と送信サーバーは必ず同時に切り替える(Gmail 経由で From だけ変えると SPF/DMARC で失敗するため)。
# - 対象でも設定が欠けていれば Gmail 経路で送る(案内を止めない)。配送確認メールだけは Probe が送信前に止める。
# - ENV は送信時に読む。Puma 内のジョブと cron の rails runner(締め切りリマインド)の両方に同じ値が必要。
module MailDeliverySuppressions
  class SenderRoute
    SCOPE_KEY = "ANNOUNCEMENT_MAIL_SENDER_SCOPE".freeze
    ADDRESS_KEY = "ANNOUNCEMENT_SMTP_ADDRESS".freeze
    PORT_KEY = "ANNOUNCEMENT_SMTP_PORT".freeze
    USER_NAME_KEY = "ANNOUNCEMENT_SMTP_USER_NAME".freeze
    PASSWORD_KEY = "ANNOUNCEMENT_SMTP_PASSWORD".freeze
    RETURN_PATH_KEY = "ANNOUNCEMENT_MAIL_RETURN_PATH".freeze
    FROM_ADDRESS_KEY = "ANNOUNCEMENT_MAIL_FROM_ADDRESS".freeze
    REQUIRED_KEYS = [ADDRESS_KEY, USER_NAME_KEY, PASSWORD_KEY, RETURN_PATH_KEY].freeze

    SCOPE_KINDS = {
      "probe" => [PROBE_KIND],
      "announcements" => KINDS.keys + [PROBE_KIND]
    }.freeze
    # From・Return-Path は XServer で送れるドメインのアドレスに限る(打ち間違いで通知が他所へ戻るのを防ぐ)。
    SENDER_DOMAIN = "be-my-style.jp".freeze
    DEFAULT_FROM_ADDRESS = "info@be-my-style.jp".freeze
    DEFAULT_PORT = 465
    LOG_TAG = "[MailDeliverySuppressions::SenderRoute]".freeze

    def self.mail_options(kind, env = ENV)
      new(env).mail_options(kind)
    end

    def initialize(env = ENV)
      @env = env
    end

    # 設定された段階(未設定・不明な値は "gmail")。
    def scope
      raw = value(SCOPE_KEY)
      SCOPE_KINDS.key?(raw) ? raw : "gmail"
    end

    def applies?(kind)
      SCOPE_KINDS.fetch(scope, []).include?(kind)
    end

    # 専用経路で送れない理由(キー名と理由だけ。値は出さない)。
    def problems
      missing = REQUIRED_KEYS.select { |key| value(key).nil? }.map { |key| "#{key}(未設定)" }
      invalid = [RETURN_PATH_KEY, FROM_ADDRESS_KEY].reject { |key| value(key).nil? || sender_domain?(value(key)) }
                                                    .map { |key| "#{key}(@#{SENDER_DOMAIN} 以外)" }
      invalid << "#{PORT_KEY}(数値でない)" if value(PORT_KEY) && !value(PORT_KEY).match?(/\A\d+\z/)
      missing + invalid
    end

    def ready?
      problems.empty?
    end

    # この種類のメールを実際に送る経路。
    def route_for(kind)
      applies?(kind) && ready? ? "xserver" : "gmail"
    end

    # mail(...) に merge するオプション。対象外・設定不足なら {} を返し、従来の Gmail 経路になる。
    def mail_options(kind)
      return {} unless applies?(kind)

      unless ready?
        Rails.logger.warn("#{LOG_TAG} 設定不足のため従来の送信経路を使用 kind=#{kind} problems=#{problems.join(',')}")
        return {}
      end

      { from: MailFrom.music(from_address), delivery_method_options: smtp_settings }
    end

    # SMTP の MAIL FROM(エンベロープ送信者)にするアドレス。配送通知はここへ戻る。対象外・設定不足なら nil。
    # Return-Path ヘッダーは最終の受信サーバーが付けるものなので、送るメールには入れない。
    def envelope_from(kind)
      value(RETURN_PATH_KEY) if applies?(kind) && ready?
    end

    # 状態確認用(キー名・段階だけ。値は出さない)。
    def summary
      "sender_scope=#{scope} sender_ready=#{ready?}" + (ready? ? "" : " sender_problems=#{problems.join(',')}")
    end

    private

    def from_address
      value(FROM_ADDRESS_KEY) || DEFAULT_FROM_ADDRESS
    end

    def sender_domain?(address)
      address.count("@") == 1 && address.split("@", 2).last.casecmp?(SENDER_DOMAIN) && !address.match?(/[\s<>,]/)
    end

    # delivery_method_options は共通の smtp_settings(Gmail)に上書き merge されるため、全キーを明示する。
    # 465 は接続開始時から TLS、それ以外は STARTTLS 必須(BusinessMail::SenderConfig と同じ)。
    def smtp_settings
      port = value(PORT_KEY) ? Integer(value(PORT_KEY), 10) : DEFAULT_PORT
      implicit_tls = port == 465
      {
        address: value(ADDRESS_KEY),
        port: port,
        domain: SENDER_DOMAIN,
        user_name: value(USER_NAME_KEY),
        password: value(PASSWORD_KEY),
        authentication: :login,
        tls: implicit_tls ? true : nil,
        ssl: implicit_tls ? true : nil,
        enable_starttls: implicit_tls ? nil : true,
        enable_starttls_auto: nil,
        openssl_verify_mode: "peer"
      }
    end

    # systemd の `Environment=KEY=` は空文字になるため、空白のみも未設定として扱う。
    def value(key)
      raw = @env[key].to_s.strip
      raw.empty? ? nil : raw
    end
  end
end
