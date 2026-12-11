require "rails_helper"

# 宛先はすべて factory の架空アドレス(example.com)か、example.net の架空アドレス。
RSpec.describe MailDeliverySuppressions::DsnIngestor do
  include ActiveSupport::Testing::TimeHelpers

  let(:target) { FactoryBot.create(:customer, name: "届かない人") }
  let(:other) { FactoryBot.create(:customer, name: "届く人") }

  before { ActionMailer::Base.deliveries.clear }
  after { travel_back }

  # 管理画面の一斉配信と同じ経路(AdminBulkMailDeliveryJob)で、1人1通ずつ実際に送る。
  def send_bulk_mail(*customers)
    @bulk_sequence = (@bulk_sequence || 0) + 1
    bulk_mail = AdminBulkMail.create!(subject: "お知らせ#{@bulk_sequence}", body: "本文", request_token: "token-#{SecureRandom.hex(4)}",
                                      recipients_count: customers.size)
    recipients = customers.map do |customer|
      bulk_mail.recipients.create!(customer: customer, email_digest: AdminBulkMailRecipient.email_digest_for(customer.email))
    end
    recipients.each { |recipient| AdminBulkMailDeliveryJob.perform_now(recipient.id) }
    recipients.map(&:reload)
  end

  def last_delivery_for(customer)
    MailDelivery.where(customer_id: customer.id).order(:id).last
  end

  def ingest(raw)
    described_class.call(raw).map(&:outcome)
  end

  def final_failure_for(customer, **options)
    build_dsn(message_id: last_delivery_for(customer).message_id, recipient: customer.email, **options)
  end

  def fail_three_separate_mails!(customer)
    3.times do
      send_bulk_mail(customer)
      expect(ingest(final_failure_for(customer))).to eq([:recorded])
    end
  end

  describe "送信記録" do
    it "案内メール1通ごとに BeMyStyle の Message-ID と宛先のダイジェストを残し、アドレスそのものは保存しない" do
      send_bulk_mail(target)

      mail = ActionMailer::Base.deliveries.last
      delivery = last_delivery_for(target)
      expect(mail.message_id).to end_with("@be-my-style.com")
      expect(mail.header["X-BeMyStyle-Mail-Kind"].value).to eq("bulk_mail")
      expect(delivery).to have_attributes(message_id: mail.message_id, kind: "bulk_mail",
                                          email_digest: MailDeliverySuppressions.email_digest(target.email))
      expect(delivery.attributes.values.compact.map(&:to_s)).not_to include(target.email)
    end

    it "案内メール以外(フォロー通知)は記録しない" do
      CustomerMailer.with(ac_customer: other, ps_customer: target).create_follow_mail.deliver_now

      expect(ActionMailer::Base.deliveries.size).to eq(1)
      expect(MailDelivery.count).to eq(0)
    end
  end

  describe "数えない通知" do
    it "再試行中の通知(Action: delayed)が3回来ても最終失敗は0件で、止めない" do
      send_bulk_mail(target)

      results = 3.times.map { ingest(final_failure_for(target, action: "delayed", status: "4.4.1")) }

      expect(results).to eq([[:not_counted]] * 3)
      expect(MailDeliveryFailure.count).to eq(0)
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end

    it "別々の3通に delayed が来ても止めない" do
      3.times do
        send_bulk_mail(target)
        ingest(final_failure_for(target, action: "delayed", status: "4.2.0"))
      end

      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end

    it "Action が failed 以外(delayed・relayed・delivered)なら、Status が宛先側のコードでも数えない" do
      %w[delayed relayed delivered].each do |action|
        send_bulk_mail(target)
        expect(ingest(final_failure_for(target, action: action, status: "5.1.1"))).to eq([:not_counted])
      end

      expect(MailDeliveryFailure.count).to eq(0)
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end

    it "送信者側・経路側・理由不明の最終失敗は、別々の3通でも0件で止めない" do
      # 5.1.7/5.1.8: 送信者アドレスの問題、5.4.4: 経路(DNS)、5.7.x: ポリシー・認証、
      # 5.1.0/5.1.2/5.2.0: 宛先側と特定できない、4.x.x: 一時的、nil: Status が無い
      %w[5.1.7 5.1.8 5.4.4 5.7.1 5.7.26 5.1.0 5.1.2 5.2.0 5.3.0 4.4.7].push(nil).each do |status|
        send_bulk_mail(target)
        expect(ingest(final_failure_for(target, status: status))).to eq([:not_counted]), "status=#{status.inspect}"
      end

      expect(MailDeliveryFailure.count).to eq(0)
      expect(MailDelivery.where(customer_id: target.id).count).to eq(11)
      expect(MailDeliverySuppression.count).to eq(0)
    end

    it "SMTP 認証失敗で送れなかったメールは送信記録にも失敗にも数えない" do
      allow(AdminBulkMailer).to receive(:member_mail).and_raise(Net::SMTPAuthenticationError, "535 auth")

      3.times { send_bulk_mail(target) }

      expect(MailDelivery.count).to eq(0)
      expect(MailDeliveryFailure.count).to eq(0)
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end

    it "BeMyStyle の送信記録に無い Message-ID の通知(個人のメールなど)は使わない" do
      raw = build_dsn(message_id: "personal-#{SecureRandom.hex(4)}@mail.example.com", recipient: target.email)

      expect(ingest(raw)).to eq([:unmatched])
      expect(MailDeliveryFailure.count).to eq(0)
    end

    it "送信記録の宛先と通知の宛先が一致しなければ使わない" do
      send_bulk_mail(target)
      raw = build_dsn(message_id: last_delivery_for(target).message_id, recipient: "someone-else@example.net")

      expect(ingest(raw)).to eq([:recipient_mismatch])
      expect(MailDeliveryFailure.count).to eq(0)
    end

    it "構造化された配送通知ではないメールは、本文に Message-ID や宛先が書いてあっても使わない" do
      MailDelivery.create!(message_id: "fixture-original-0001@be-my-style.com",
                           email_digest: MailDeliverySuppressions.email_digest("no-such-user@example.net"),
                           kind: "event_announcement", mail_ref: "event_announcement/event-1", sent_at: 1.hour.ago)
      raw = file_fixture("mail_delivery_suppressions/plain_text_bounce.eml").binread

      expect(ingest(raw)).to eq([:not_dsn])
      expect(MailDeliveryFailure.count).to eq(0)
    end

    it "30日より前の最終失敗は数えない" do
      travel_to(Time.zone.parse("2026-11-01 10:00"))
      send_bulk_mail(target)
      ingest(final_failure_for(target))
      travel_to(Time.zone.parse("2026-12-05 10:00"))
      2.times do
        send_bulk_mail(target)
        ingest(final_failure_for(target))
      end

      expect(MailDeliveryFailure.where(email_digest: MailDeliverySuppressions.email_digest(target.email)).count).to eq(3)
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end
  end

  describe "数える通知" do
    it "宛先側の理由と特定できる 5.1.1・5.1.3・5.1.6・5.2.1・5.2.2 の最終失敗だけを数える" do
      %w[5.1.1 5.1.3 5.1.6 5.2.1 5.2.2].each do |status|
        send_bulk_mail(target)
        expect(ingest(final_failure_for(target, status: status))).to eq([:recorded]), "status=#{status}"
      end

      expect(MailDeliveryFailure.pluck(:status_code)).to eq(%w[5.1.1 5.1.3 5.1.6 5.2.1 5.2.2])
    end
  end

  describe "重複の扱い" do
    it "同じ1通の最終失敗を重複して取り込んでも1件" do
      send_bulk_mail(target)
      raw = final_failure_for(target)

      first = ingest(raw)
      again = ingest(raw)
      another_notice = ingest(final_failure_for(target, dsn_id: "second-notice"))

      expect([first, again, another_notice]).to eq([[:recorded], [:duplicate], [:duplicate]])
      expect(MailDeliveryFailure.count).to eq(1)
    end

    it "同じ案内の再試行(Message-ID は別、同じ1通)の失敗も1件" do
      send_bulk_mail(target)
      original = last_delivery_for(target)
      retry_delivery = MailDelivery.create!(message_id: "retry-#{SecureRandom.hex(4)}@be-my-style.com",
                                            email_digest: original.email_digest, customer_id: target.id,
                                            kind: original.kind, mail_ref: original.mail_ref, sent_at: Time.current)

      ingest(build_dsn(message_id: original.message_id, recipient: target.email))
      ingest(build_dsn(message_id: retry_delivery.message_id, recipient: target.email))
      ingest(build_dsn(message_id: retry_delivery.message_id, recipient: target.email, dsn_id: "x"))

      expect(MailDeliveryFailure.count).to eq(1)
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end
  end

  describe "停止と解除" do
    before { enforce_mail_delivery_suppression! }

    it "2通の最終失敗ではまだ止めない" do
      2.times do
        send_bulk_mail(target)
        ingest(final_failure_for(target))
      end

      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end

    it "別々の3通が最終失敗したら4通目は抑止し、同じ配信のほかの宛先には送る" do
      fail_three_separate_mails!(target)

      suppression = MailDeliverySuppression.for_email(target.email)
      expect(suppression).to be_active
      expect(suppression).to have_attributes(customer_id: target.id, failure_count: 3, last_status_code: "5.1.1")
      expect(suppression.reason).to include("3通", "5.1.1")
      expect(suppression.last_failed_at).to be_present

      ActionMailer::Base.deliveries.clear
      target_recipient, other_recipient = send_bulk_mail(target, other)

      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[other.email]])
      expect(target_recipient).to be_skipped
      expect(target_recipient.failure_reason).to eq("宛先エラーが続いたため配信停止中")
      expect(other_recipient).to be_sent
    end

    it "解除後は送信を再開し、過去の同じ3件を取り込み直しても再び止めない" do
      fail_three_separate_mails!(target)
      old_notices = MailDelivery.where(customer_id: target.id).order(:id).map do |delivery|
        build_dsn(message_id: delivery.message_id, recipient: target.email)
      end
      MailDeliverySuppression.for_email(target.email).release!(FactoryBot.create(:admin))

      ActionMailer::Base.deliveries.clear
      send_bulk_mail(target)
      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[target.email]])

      old_notices.each { |raw| expect(ingest(raw)).to eq([:duplicate]) }
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)

      # 解除の後に送った別々の3通が最終失敗したら、また止める。
      ingest(final_failure_for(target))
      2.times do
        send_bulk_mail(target)
        ingest(final_failure_for(target))
      end
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(true)
    end

    it "解除前に送ったメールの最終失敗が解除後に届いても、次の停止判定に数えない" do
      send_bulk_mail(target)
      pending_notice = final_failure_for(target)
      fail_three_separate_mails!(target)
      MailDeliverySuppression.for_email(target.email).release!(nil)

      expect(ingest(pending_notice)).to eq([:recorded])

      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end

    it "確認済みの新しいアドレスには、旧アドレスの失敗を引き継がない" do
      fail_three_separate_mails!(target)
      target.skip_reconfirmation!
      target.update!(email: "new-address-#{target.id}@example.com")

      ActionMailer::Base.deliveries.clear
      recipient, = send_bulk_mail(target)

      expect(recipient).to be_sent
      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[target.email]])
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)

      # 新しいアドレスでの失敗は1件目から数え直す。
      ingest(final_failure_for(target))
      expect(MailDeliverySuppressions.suppressed?(target.email)).to be(false)
    end
  end

  describe "記録のみ(既定)" do
    it "停止条件に達した宛先を記録するが、4通目以降も送り、管理者の解除後は過去の通知の再取得で再停止しない" do
      expect(MailDeliverySuppressions.enforced?).to be(false)
      fail_three_separate_mails!(target)

      suppression = MailDeliverySuppression.for_email(target.email)
      expect(suppression).to be_active
      expect(MailDeliverySuppressions.reached?(target.email)).to be(true)

      ActionMailer::Base.deliveries.clear
      target_recipient, other_recipient = send_bulk_mail(target, other)
      expect(ActionMailer::Base.deliveries.map(&:to)).to contain_exactly([target.email], [other.email])
      expect([target_recipient, other_recipient]).to all(be_sent)

      old_notices = MailDelivery.where(customer_id: target.id).order(:id).map do |delivery|
        build_dsn(message_id: delivery.message_id, recipient: target.email)
      end
      suppression.release!(FactoryBot.create(:admin))

      expect(old_notices.flat_map { |raw| ingest(raw) }).to eq(%i[duplicate duplicate duplicate recorded])
      expect(MailDeliverySuppressions.reached?(target.email)).to be(false)
      expect(suppression.reload).to be_released
    end
  end

  describe "Gmail 形式の配送通知" do
    it "構造化された項目(Final-Recipient・Action・Status・元の Message-ID)だけで最終失敗と判断する" do
      delivery = MailDelivery.create!(message_id: "fixture-original-0001@be-my-style.com",
                                      email_digest: MailDeliverySuppressions.email_digest("no-such-user@example.net"),
                                      kind: "event_announcement", mail_ref: "event_announcement/event-1",
                                      sent_at: Time.zone.parse("2026-12-10 09:00"))
      raw = file_fixture("mail_delivery_suppressions/gmail_style_5_1_1.eml").binread

      travel_to(Time.zone.parse("2026-12-11 09:00")) do
        expect(ingest(raw)).to eq([:recorded])
        expect(ingest(raw)).to eq([:duplicate])
      end

      failure = MailDeliveryFailure.last
      expect(failure).to have_attributes(mail_delivery_id: delivery.id, status_code: "5.1.1")
      expect(failure.failed_at).to be_within(1.second).of(Time.zone.parse("2026-12-11 03:00:04"))
    end
  end
end
