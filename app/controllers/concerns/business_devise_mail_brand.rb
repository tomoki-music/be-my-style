# NAKAMA の登録・確認メールの再送・パスワード再設定の画面から送る Devise のメールを、NAKAMA の案内にする(Public::Mailer)。
module BusinessDeviseMailBrand
  extend ActiveSupport::Concern

  included do
    before_action :use_business_devise_mail_brand
  end

  private

  def use_business_devise_mail_brand
    Current.devise_mail_brand = Public::Mailer::BUSINESS_BRAND
  end
end
