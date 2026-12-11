module MailDeliverySuppressions
  # 配送確認メールを1通送る。宛先は運営のドメイン(ALLOWED_DOMAINS)のアドレスだけで、会員のアドレスには送らない。
  # 返り値の message_id は、戻ってきた通知(inspect_dsn)と照合するために使う(アドレスは返さない)。
  class Probe
    ALLOWED_DOMAINS = %w[be-my-style.jp be-my-style.com].freeze

    class NotAllowed < StandardError; end

    Result = Struct.new(:message_id, :token, keyword_init: true)

    def self.call(to)
      new(to).call
    end

    def initialize(to)
      @to = to.to_s.strip.downcase
    end

    def call
      domain = @to.split("@", 2).last.to_s
      raise NotAllowed, "運営のドメイン(#{ALLOWED_DOMAINS.join(', ')})のアドレスだけに送れます" unless @to.count("@") == 1 && ALLOWED_DOMAINS.include?(domain)
      raise NotAllowed, "会員のメールアドレスには送れません" if Customer.where(email: @to).exists?

      token = SecureRandom.hex(6)
      message = MailDeliveryProbeMailer.probe(to: @to, token: token).deliver_now
      Result.new(message_id: message.message_id, token: token)
    end
  end
end
