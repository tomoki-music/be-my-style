# BeMyStyle が実際に送った案内メール1通(1宛先)の記録。配送通知(DSN)の Message-ID・宛先と照合するために使う。
# アドレスそのものは持たず、照合用の email_digest だけを保存する。
# kind:     案内の種類(MailDeliverySuppressions::KINDS)
# mail_ref: 論理的に同じ1通を表す値。同じ案内の再試行は同じ mail_ref になり、失敗を二重に数えない。
class MailDelivery < ApplicationRecord
  belongs_to :customer, optional: true
  has_many :failures, class_name: "MailDeliveryFailure", dependent: :delete_all
end
