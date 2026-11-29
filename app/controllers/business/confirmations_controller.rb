# NAKAMA の確認メールのリンク先(/business/confirmation)と、確認メールの再送。
# 確認後の行き先(オンボーディング・招待先)は音楽側と共通の Public::ConfirmationsController に任せる。
class Business::ConfirmationsController < Public::ConfirmationsController
  include DomainScopedAuth
  include BusinessDeviseMailBrand

  domain_auth_for :business

  protected

  def after_resending_confirmation_instructions_path_for(_resource_name)
    auth_sign_in_path
  end
end
