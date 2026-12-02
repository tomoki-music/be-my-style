# 音楽側(BeMyStyle)をホーム画面に追加したときのアイコン設定(Web App Manifest)。
# ログイン前の画面からも読み込まれ、会員データは含めないため認証を外す。
class Public::AppManifestsController < ApplicationController
  skip_before_action :authenticate_customer!

  def show
    expires_in 1.hour, public: true
    render formats: :json, content_type: "application/manifest+json"
  end
end
