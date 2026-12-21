# 通知メールの From 表示名をプラットフォームごとに分ける。アドレスと送信経路はここでは変えない。
# - 音楽: MusicMail::SenderConfig が有効なとき info@be-my-style.jp + XServer、無効なら共通の Gmail SMTP 経路のまま。
#   案内メールは MailDeliverySuppressions::SenderRoute が有効ならそちらを優先する。
# - ビジネス: NAKAMA のメールは BusinessMail::SenderConfig.headers 経由で、NAKAMA 専用が有効なとき nakama@be-my-style.jp、
#   従来の設定が有効なとき info@be-my-style.jp に切り替わる。
# 学習・歌声・管理者向けのメールは対象外で、従来の既定のまま。
module MailFrom
  LEGACY_ADDRESS = "from@example.com".freeze
  MUSIC_NAME = "BeMyStyle運営事務局".freeze
  BUSINESS_NAME = "NAKAMA運営事務局".freeze

  def self.music(address = LEGACY_ADDRESS)
    "#{MUSIC_NAME} <#{address}>"
  end

  def self.business(address = LEGACY_ADDRESS)
    "#{BUSINESS_NAME} <#{address}>"
  end
end
