# 配送通知の専用受信箱を読み、宛先エラーの判定に回す(cron から bin/run_mail_delivery_suppression_poll で同期実行する)。
module MailDeliverySuppressions
  class PollInboxJob < ApplicationJob
    queue_as :default

    def perform
      MailDeliverySuppressions::ImapPoller.call.summary
    end
  end
end
