# 配送通知がどの受信箱に戻り、元メールの Message-ID と宛先が通知に残るかを確かめるための確認メール。
# 運営が管理するテスト用アドレスにだけ送る(MailDeliverySuppressions::Probe が宛先を確かめてから呼ぶ)。
# 案内メールと同じ印(Message-ID・種類・ref)を付け、同じ送信経路で送る。
class MailDeliveryProbeMailer < ApplicationMailer
  default from: MailFrom.music

  def probe(to:, token:)
    @token = token
    track_announcement_mail(kind: MailDeliverySuppressions::PROBE_KIND, ref: "probe-#{token}")
    mail(to: to, subject: "【BeMyStyle】配送確認テスト（運営用・返信不要）") do |format|
      format.text
    end
  end
end
