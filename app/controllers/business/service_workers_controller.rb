# NAKAMA の Service Worker(/business/sw.js)。Web Push を受けて通知を表示し、ホーム画面アイコンのバッジを更新する。
# - 置き場所は /business 直下で、範囲(scope)を /business にするため Service-Worker-Allowed を付ける。
# - 更新がすぐ届くようブラウザにキャッシュさせない。ログイン前でも読み込めるよう認証を外す(会員データは含まない)。
# - 画面の取得(fetch)は横取りしない(オフライン用のキャッシュは持たない)。
class Business::ServiceWorkersController < ApplicationController
  skip_before_action :authenticate_customer!
  # JavaScript を GET で返すため、Rails の別オリジン読み込み防止(script タグ向け)の対象から外す。Service Worker は同一オリジンからしか登録できない。
  skip_after_action :verify_same_origin_request

  def show
    response.headers["Service-Worker-Allowed"] = business_root_path
    response.headers["Cache-Control"] = "no-cache"
    render formats: :js, content_type: "application/javascript"
  end
end
