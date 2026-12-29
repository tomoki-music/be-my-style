# セッションの有無にかかわらず読み込む。会員情報は含めない。
class Public::ServiceWorkersController < ApplicationController
  skip_before_action :authenticate_customer!, :ensure_music_domain_access_for_public_routes!
  skip_after_action :verify_same_origin_request

  def show
    response.headers["Cache-Control"] = "no-cache"
    render formats: :js, content_type: "application/javascript"
  end
end
