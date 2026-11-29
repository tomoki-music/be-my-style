# NAKAMA をホーム画面に追加したときの Web アプリの設定(Web App Manifest)。
# ホーム画面のアイコンへの未読バッジ(Badging API)は、ここで NAKAMA が Web アプリとして登録されていることが前提になる。
# ログイン前の画面からも読み込まれ、会員データは含めないため認証を外す。
class Business::AppManifestsController < ApplicationController
  skip_before_action :authenticate_customer!

  def show
    expires_in 1.hour, public: true
    render formats: :json, content_type: "application/manifest+json"
  end
end
