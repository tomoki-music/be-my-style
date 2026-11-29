require "cgi"
require "uri"

# Devise のメール(確認・パスワード再設定)のボタンのリンクを、request spec で開ける「パス?クエリ」にする。
module DeviseMailLink
  def devise_mail_link_path(mail = ActionMailer::Base.deliveries.last)
    href = CGI.unescapeHTML(mail.body.decoded.match(/href="([^"]+)"/)[1])
    uri = URI.parse(href)
    [uri.path, uri.query].compact.join("?")
  end
end

RSpec.configure do |config|
  config.include DeviseMailLink, type: :request
end
