# 宛先側の理由で最終失敗した案内メール1通。(email_digest, mail_ref) で一意のため、
# 同じ配送通知の再取り込み・同じ1通への複数の通知・同じ案内の再試行は1件にしかならない。
# status_code は配送通知の Status(例: 5.1.1)。診断文(Diagnostic-Code)は宛先アドレスを含みうるため保存しない。
class MailDeliveryFailure < ApplicationRecord
  belongs_to :mail_delivery
end
