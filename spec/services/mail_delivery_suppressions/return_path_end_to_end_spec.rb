require "rails_helper"

# 送信経路を案内4種に切り替えた状態で、
#   送信記録 → 専用受信箱(127.0.0.1 の FakeImapServer)を cron と同じ PollInboxJob で取り込み → 停止判定 → 次の送信
# までを、設定値の読み込み(ENV)も含めて通す。宛先・受信箱・通知はすべて example.com / example.net の架空のもの。
RSpec.describe "案内メールの宛先エラー自動停止(送信から次の送信まで)", type: :mailer do
  let(:server) { FakeImapServer.new }
  let(:target) { FactoryBot.create(:customer, name: "届かない人") }
  let(:other) { FactoryBot.create(:customer, name: "届く人") }
  let(:sender) { FactoryBot.create(:customer, name: "主催") }
  let(:event) { FactoryBot.create(:event, :event_with_songs, customer: sender) }
  let(:base_settings) do
    announcement_route_settings(scope: "announcements").merge(
      "MAIL_SUPPRESSION_IMAP_HOST" => "127.0.0.1",
      "MAIL_SUPPRESSION_IMAP_PORT" => server.port.to_s,
      "MAIL_SUPPRESSION_IMAP_USER_NAME" => "bounce-box@example.com",
      "MAIL_SUPPRESSION_IMAP_PASSWORD" => "fake-box-pass",
      "MAIL_SUPPRESSION_IMAP_SSL" => "false",
      "MAIL_DELIVERY_SUPPRESSION_ENFORCED" => nil
    )
  end

  around do |example|
    example.run
  ensure
    server.stop
  end

  before do
    target.update_columns(email: "no-such-user-#{target.id}@example.com")
    other.update_columns(email: "reachable-#{other.id}@example.net")
    stub_settings(base_settings)
    ActionMailer::Base.deliveries.clear
  end

  def enforce!(enabled = true)
    stub_settings("MAIL_DELIVERY_SUPPRESSION_ENFORCED" => enabled ? "true" : nil)
  end

  # cron(bin/run_mail_delivery_suppression_poll)と同じ入口で取り込む。
  def poll
    MailDeliverySuppressions::PollInboxJob.perform_now
  end

  def send_event_announcement(customer)
    CustomerMailer.with(ac_customer: sender, ps_customer: customer, event_id: event.id).create_event_mail.deliver_now
  end

  def send_entry_invitation(customer)
    invitation = FactoryBot.create(:entry_invitation, event_for_invitation: event, customer: customer, requested_by_customer: sender)
    EntryInvitationMailer.invite(invitation).deliver_now
  end

  def send_bulk_mail(*customers)
    bulk_mail = AdminBulkMail.create!(subject: "お知らせ", body: "本文", request_token: "token-#{SecureRandom.hex(4)}",
                                      recipients_count: customers.size)
    recipients = customers.map do |customer|
      bulk_mail.recipients.create!(customer: customer, email_digest: AdminBulkMailRecipient.email_digest_for(customer.email))
    end
    recipients.each { |recipient| AdminBulkMailDeliveryJob.perform_now(recipient.id) }
    recipients.map(&:reload)
  end

  def last_sent_to(customer)
    ActionMailer::Base.deliveries.reverse.find { |mail| mail.to == [customer.email] }
  end

  # 送った1通に対する通知を、専用受信箱に届いたものとして置く。
  def bounce(customer, **options)
    mail = last_sent_to(customer)
    server.add_message(build_dsn(message_id: mail.message_id, recipient: customer.email, **options))
  end

  def failures_for(customer)
    MailDeliveryFailure.where(email_digest: MailDeliverySuppressions.email_digest(customer.email)).count
  end

  it "案内は専用経路で送られ、配送通知の戻り先(エンベロープ送信者)は専用受信箱になる" do
    send_event_announcement(target)

    mail = last_sent_to(target)
    expect(mail.smtp_envelope_from).to eq("bounce@be-my-style.jp")
    expect(MailDelivery.find_by!(message_id: mail.message_id)).to have_attributes(kind: "event_announcement", customer_id: target.id)
  end

  it "Gmail の「45時間再試行します」に当たる遅延通知(Action: delayed・4.4.1)は3回来ても0件" do
    send_event_announcement(target)
    3.times { bounce(target, action: "delayed", status: "4.4.1") }

    expect(poll).to include("status=ok", "fetched=3", "not_counted=3")
    expect(failures_for(target)).to eq(0)
    expect(MailDeliverySuppressions.reached?(target.email)).to be(false)
  end

  it "同じ1通の最終失敗は、別の通知として何通届いても・読み直しても1件" do
    send_event_announcement(target)
    bounce(target)
    bounce(target) # 同じ通知がもう1通
    bounce(target, dsn_id: "resent-notice") # 同じ1通への別の通知

    expect(poll).to include("recorded=1", "duplicate=2")
    MailDeliveryInboxCursor.update_all(last_uid: 0) # 取り込み位置の記録前に落ちて読み直した状態
    expect(poll).to include("duplicate=3")
    expect(failures_for(target)).to eq(1)
  end

  context "同じ宛先への異なる3通が宛先側の理由で最終失敗したとき" do
    before do
      send_event_announcement(target)
      bounce(target, status: "5.1.1")
      send_bulk_mail(target)
      bounce(target, status: "5.2.1")
      send_entry_invitation(target)
      bounce(target, status: "5.1.1")
      send_bulk_mail(other) # 他の宛先は届いていて通知も来ない

      expect(poll).to include("recorded=3")
      expect(failures_for(target)).to eq(3)
      expect(MailDeliverySuppressions.reached?(target.email)).to be(true)
      expect(MailDeliverySuppressions.reached?(other.email)).to be(false)
      ActionMailer::Base.deliveries.clear
    end

    it "送信抑止を有効にしていれば4通目はその宛先にだけ送らず、別の宛先には送る" do
      enforce!

      target_recipient, other_recipient = send_bulk_mail(target, other)
      send_event_announcement(target)
      send_event_announcement(other)

      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[other.email], [other.email]])
      expect(ActionMailer::Base.deliveries.map(&:smtp_envelope_from)).to all(eq("bounce@be-my-style.jp"))
      expect(target_recipient).to be_skipped
      expect(other_recipient).to be_sent
      expect(MailDelivery.where(customer_id: target.id).count).to eq(3) # 止めた分は送信記録も増えない
    end

    it "記録のみ(既定)では4通目も送る" do
      send_bulk_mail(target, other)
      send_event_announcement(target)

      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[target.email], [other.email], [target.email]])
    end

    it "管理者が解除すれば送信を再開し、過去の通知を読み直しても再停止しない" do
      enforce!
      MailDeliverySuppression.active.find_by!(email_digest: MailDeliverySuppressions.email_digest(target.email))
                             .release!(nil)

      MailDeliveryInboxCursor.update_all(last_uid: 0)
      expect(poll).to include("duplicate=3")
      send_event_announcement(target)

      expect(MailDeliverySuppressions.reached?(target.email)).to be(false)
      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[target.email]])
      expect(ActionMailer::Base.deliveries.last.smtp_envelope_from).to eq("bounce@be-my-style.jp")
    end
  end
end
