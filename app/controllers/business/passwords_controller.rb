class Business::PasswordsController < Public::PasswordsController
  include DomainScopedPassword
  include BusinessDeviseMailBrand

  domain_auth_for :business

  protected

  # 再設定後にログインできない(メール未確認など)ときは、NAKAMA のログイン画面で案内する。
  def after_resetting_password_path_for(resource)
    signed_in?(resource_name) ? super : auth_sign_in_path
  end
end
