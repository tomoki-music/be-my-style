# 音楽側(BeMyStyle)の会員向けメールを info@be-my-style.jp から XServer SMTP 経由で送るための設定。
#
# - SMTP の認証情報は NAKAMA と同じ BUSINESS_SMTP_*(info@be-my-style.jp)を使い、二重管理しない。
#   切り替えは音楽側だけの MUSIC_MAIL_SENDER_ENABLED="true"(厳密一致)で行う。
# - 対象は ApplicationMailer で music_sender を宣言したメールと、音楽側の画面から送る Devise のメール。
#   NAKAMA・学習・歌声・管理者向けのメールはこの設定に関係なく従来のまま。
# - 案内4種は SenderRoute(専用の戻り先)で送れるならそちらを優先する(配信エラー自動停止のため)。
# - 有効化しているのに SMTP 設定が欠けていれば MisconfiguredError で送信を失敗させる。
#   従来の経路(個人の Gmail)へ黙って戻さず、認証・パスワード再設定メールの送信障害もエラーログで気づけるようにする。
module MusicMail
  class SenderConfig
    class MisconfiguredError < StandardError; end

    ENABLED_KEY = "MUSIC_MAIL_SENDER_ENABLED".freeze
    FROM_ADDRESS = BusinessMail::SenderConfig::FROM_ADDRESS
    FROM = MailFrom.music(FROM_ADDRESS).freeze
    LOG_TAG = "[MusicMail::SenderConfig]".freeze

    # mail(...) に merge するオプション。無効時は {} を返し、従来どおりの From・送信経路になる。
    def self.mail_options(env = ENV)
      return {} unless env[ENABLED_KEY] == "true"

      config = BusinessMail::SenderConfig.new(env)
      missing = config.missing_keys
      if missing.any?
        # キー名だけを出す(値は出さない)。
        message = "#{LOG_TAG} 有効化されていますが SMTP 設定が不足しているため送信しません missing=#{missing.join(',')}"
        Rails.logger.error(message)
        raise MisconfiguredError, message
      end

      { from: FROM, reply_to: FROM, delivery_method_options: config.smtp_settings }
    end
  end
end
