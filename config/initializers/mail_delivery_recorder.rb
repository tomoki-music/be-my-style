require Rails.root.join("lib/mail_delivery_recorder").to_s

ActiveSupport.on_load(:action_mailer) do
  ActionMailer::Base.register_observer(MailDeliveryRecorder)
end
