# frozen_string_literal: true

class Public::ConfirmationsController < Devise::ConfirmationsController
  include MusicDeviseMailBrand
  include BusinessReturnPath

  CONFIRMATION_REDIRECT_DOMAIN_PATHS = {
    "business" => :business_root_path,
    "learning" => :learning_root_path,
    "music" => :root_path,
    "singing" => :singing_root_path
  }.freeze

  # GET /resource/confirmation/new
  # def new
  #   super
  # end

  # POST /resource/confirmation
  # def create
  #   super
  # end

  # GET /resource/confirmation?confirmation_token=abcdef
  # def show
  #   super
  # end

  protected

  # The path used after confirmation.
  def after_confirmation_path_for(resource_name, resource)
    customer = resource.reload
    sign_in(resource_name, customer)

    path_helper = CONFIRMATION_REDIRECT_DOMAIN_PATHS.find do |domain_name, _|
      customer.has_domain?(domain_name)
    end&.last

    # 招待用URLから登録した人は、どのブラウザで確認しても先にオンボーディングへ進める(招待先へは完了後に案内する)。
    if path_helper == :business_root_path && !customer.onboarding_done? && customer.business_signup_invitation.present?
      return onboarding_step1_path
    end

    # 登録前に開こうとした Business の画面(共有URLなど)は、同じブラウザで確認したときだけセッションに残っている。
    if path_helper == :business_root_path
      return_path = take_business_return_path(customer)
      return return_path if return_path
    end

    path_helper.present? ? public_send(path_helper) : root_path
  end
end
