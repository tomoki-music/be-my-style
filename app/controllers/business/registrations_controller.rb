class Business::RegistrationsController < Public::RegistrationsController
  include DomainScopedRegistration
  include BusinessDeviseMailBrand

  domain_auth_for :business
end
