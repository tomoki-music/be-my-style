module MailDeliverySuppressions
  # 配送確認メールを1通送る。宛先は運営のドメイン(ALLOWED_DOMAINS)のアドレスだけで、会員のアドレスには送らない。
  # 返り値の message_id は、戻ってきた通知(inspect_dsn)と照合するために使う(アドレスは返さない)。
  class Probe
    ALLOWED_DOMAINS = %w[be-my-style.jp be-my-style.com].freeze

    class NotAllowed < StandardError; end
    # 専用経路(SenderRoute)を指定しているのに設定が足りない。Gmail 経路に落ちて検証を取り違えないよう送らない。
    class RouteNotReady < StandardError; end

    # status: :accepted(SMTP に渡し、受け付けられた) / :suppressed(停止中の宛先のため SMTP に渡していない)
    Result = Struct.new(:status, :message_id, :token, :route, keyword_init: true) do
      def accepted?
        status == :accepted
      end
    end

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

      route = SenderRoute.new
      if route.applies?(PROBE_KIND) && !route.ready?
        raise RouteNotReady, "#{SenderRoute::SCOPE_KEY}=#{route.scope} ですが専用経路の設定が足りません: #{route.problems.join(', ')}"
      end

      token = SecureRandom.hex(6)
      message = MailDeliveryProbeMailer.probe(to: @to, token: token).deliver_now
      # 送信抑止が有効で宛先が停止中なら、メールは作られても SMTP には渡されない(経路も Message-ID も意味を持たない)。
      return Result.new(status: :suppressed, token: token) unless message.perform_deliveries

      Result.new(status: :accepted, message_id: message.message_id, token: token, route: route.route_for(PROBE_KIND))
    end
  end
end
