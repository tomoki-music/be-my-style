# 音楽側の登録・確認メールの再送・パスワード再設定の画面から送る Devise のメールを、
# 音楽側の送信元(MusicMail::SenderConfig)で送る(Public::Mailer)。
# Public:: のコントローラー自身だけが対象。継承している学習・歌声の画面は従来のまま、
# NAKAMA の画面は BusinessDeviseMailBrand が後から上書きする。
module MusicDeviseMailBrand
  extend ActiveSupport::Concern

  included do
    before_action :use_music_devise_mail_brand, if: -> { self.class.module_parent == Public }
  end

  private

  def use_music_devise_mail_brand
    Current.devise_mail_brand = Public::Mailer::MUSIC_BRAND
  end
end
