# NAKAMA と BeMyStyle で共有する Web Push の VAPID 設定。本番は Puma の環境変数(/etc/be-my-style/puma.env)で渡す。
# - 公開鍵・秘密鍵の両方がそろったときだけ有効。欠けていれば購読も送信もしない(画面は「未読数の表示だけ」に戻る)。
# - 値は送信時に読む。変更後は Puma の再起動が必要。値そのものはログに出さない。
module Business
  module WebPush
    class Config
      PUBLIC_KEY_KEY = "BUSINESS_WEB_PUSH_VAPID_PUBLIC_KEY".freeze
      PRIVATE_KEY_KEY = "BUSINESS_WEB_PUSH_VAPID_PRIVATE_KEY".freeze
      # Push サービスが送信元に連絡するための連絡先(VAPID の sub)。
      SUBJECT = "mailto:info@be-my-style.jp".freeze

      def self.enabled?(env = ENV)
        public_key(env).present? && private_key(env).present?
      end

      def self.public_key(env = ENV)
        env[PUBLIC_KEY_KEY].to_s.strip.presence
      end

      def self.private_key(env = ENV)
        env[PRIVATE_KEY_KEY].to_s.strip.presence
      end

      def self.vapid(env = ENV)
        { subject: SUBJECT, public_key: public_key(env), private_key: private_key(env) }
      end
    end
  end
end
