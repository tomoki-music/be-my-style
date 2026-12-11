module MailDeliverySuppressions
  # 配送通知の専用受信箱(IMAP)の接続設定。値は環境変数からだけ読む。
  # 必須の値が欠けていれば configured? は false になり、取り込みはしない(案内メールの送信には影響しない)。
  class InboxConfig
    SETTING_KEYS = {
      host: "MAIL_SUPPRESSION_IMAP_HOST",
      port: "MAIL_SUPPRESSION_IMAP_PORT",
      user_name: "MAIL_SUPPRESSION_IMAP_USER_NAME",
      password: "MAIL_SUPPRESSION_IMAP_PASSWORD",
      mailbox: "MAIL_SUPPRESSION_IMAP_MAILBOX",
      ssl: "MAIL_SUPPRESSION_IMAP_SSL"
    }.freeze
    DEFAULT_PORT = 993
    DEFAULT_MAILBOX = "INBOX".freeze
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 ::1].freeze
    KEY_PURPOSE = "mail_delivery_suppressions/inbox_key".freeze

    attr_reader :host, :port, :user_name, :mailbox

    def self.from_env(source = ENV)
      new(**SETTING_KEYS.transform_values { |name| source[name].to_s })
    end

    def initialize(host:, user_name:, password:, port: "", mailbox: "", ssl: "")
      @host = host.to_s.strip
      @user_name = user_name.to_s.strip
      @password = password.to_s
      @port = port.to_s.strip.empty? ? DEFAULT_PORT : Integer(port.to_s.strip, 10)
      @mailbox = mailbox.to_s.strip.empty? ? DEFAULT_MAILBOX : mailbox.to_s.strip
      # TLS を切れるのは手元の検証用サーバー(ループバック)だけ。
      @ssl = !(ssl.to_s.strip == "false" && LOOPBACK_HOSTS.include?(@host))
    end

    def ssl?
      @ssl
    end

    def configured?
      missing_keys.empty?
    end

    # 欠けている設定の名前(値は出さない)。空文字・空白だけも欠けている扱い。
    def missing_keys
      { host: @host, user_name: @user_name, password: @password.strip }
        .select { |_name, value| value.empty? }.keys.map { |name| SETTING_KEYS.fetch(name) }
    end

    # 取り込み位置の記録に使う受信箱の識別値(接続先・ユーザー名・フォルダの HMAC。アドレスそのものは残さない)。
    def mailbox_key
      key = Rails.application.key_generator.generate_key(KEY_PURPOSE, 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, [@host.downcase, @port, @user_name.downcase, @mailbox].join("\n"))
    end

    # IMAP 接続を開いてログインする。読み取り専用で開く(EXAMINE)のは ImapPoller 側。
    def connect(open_timeout: 15)
      ssl_options = ssl? ? { verify_mode: OpenSSL::SSL::VERIFY_PEER } : false
      imap = Net::IMAP.new(@host, port: @port, ssl: ssl_options, open_timeout: open_timeout)
      imap.login(@user_name, @password)
      imap
    rescue StandardError
      begin
        imap&.disconnect
      rescue StandardError
        nil
      end
      raise
    end

    # ログ・例外表示に認証情報を出さない。
    def inspect
      "#<#{self.class.name} configured=#{configured?} port=#{@port} ssl=#{ssl?}>"
    end
  end
end
