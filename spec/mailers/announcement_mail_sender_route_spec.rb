require "rails_helper"

# 案内4種だけが段階の設定に応じて XServer 経由・Return-Path=専用受信箱に切り替わり、
# 認証・パスワード再設定・NAKAMA・その他の通知は従来の送信元・送信経路のままであることを確認する。
RSpec.describe "案内メールの送信経路(配送通知の戻り先)", type: :mailer do
  let(:jst) { Time.find_zone("Asia/Tokyo") }
  let(:sender) { FactoryBot.create(:customer, name: "主催") }
  let(:recipient) { FactoryBot.create(:customer, name: "受信") }
  let(:event) { FactoryBot.create(:event, :event_with_songs, customer: sender) }

  before { ActionMailer::Base.deliveries.clear }

  def send_four_announcements
    CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).create_event_mail.deliver_now

    bulk_mail = AdminBulkMail.create!(subject: "お知らせ", body: "本文", request_token: "token-#{SecureRandom.hex(4)}", recipients_count: 1)
    bulk_recipient = bulk_mail.recipients.create!(customer: recipient,
                                                  email_digest: AdminBulkMailRecipient.email_digest_for(recipient.email))
    AdminBulkMailer.member_mail(bulk_recipient).deliver_now

    reminder = EventDeadlineReminder.create!(event: event, kind: "entry", channel: "mail")
    delivery = reminder.deliveries.create!(customer: recipient, status: :sending)
    message = EventDeadlineReminders::MessageBuilder.call(event: event, kind: "entry", sent_at: jst.now)
    EventDeadlineReminderMailer.with(delivery: delivery, message: message).remind.deliver_now

    invitation = FactoryBot.create(:entry_invitation, event_for_invitation: event, customer: recipient, requested_by_customer: sender)
    EntryInvitationMailer.invite(invitation).deliver_now

    ActionMailer::Base.deliveries.index_by { |mail| mail.header["X-BeMyStyle-Mail-Kind"].value }
  end

  def send_other_mails
    recipient.update_columns(confirmed_at: nil)
    recipient.send_confirmation_instructions
    recipient.send_reset_password_instructions
    CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).join_event_mail.deliver_now
    CustomerMailer.with(ac_customer: sender, ps_customer: recipient).business_follow_mail.deliver_now
    ActionMailer::Base.deliveries.last(4)
  end

  def gmail_route?(mail)
    mail.delivery_method.settings[:address] != "sv00000.xserver.example" && mail.smtp_envelope_from != "bounce@be-my-style.jp" &&
      mail.header["Return-Path"].nil?
  end

  context "既定(段階の設定なし)" do
    before { stub_settings(announcement_route_settings(scope: nil)) }

    it "案内4種は従来の From・Gmail 経路で送り、Return-Path を付けない" do
      mails = send_four_announcements

      expect(mails.keys).to match_array(MailDeliverySuppressions::KINDS.keys)
      mails.each_value do |mail|
        expect(mail.from).to eq(["from@example.com"])
        expect(gmail_route?(mail)).to be(true)
      end
    end
  end

  context "probe(運営用の確認メールだけ専用経路)" do
    before { stub_settings(announcement_route_settings(scope: "probe")) }

    it "案内4種はまだ Gmail 経路のまま" do
      expect(send_four_announcements.values.map { |mail| gmail_route?(mail) }).to all(be(true))
    end
  end

  context "announcements(案内4種を専用経路)" do
    before { stub_settings(announcement_route_settings(scope: "announcements")) }

    it "案内4種は be-my-style.jp の From・XServer で送り、エンベロープ送信者を専用受信箱にする(送信記録も残す)" do
      mails = send_four_announcements

      mails.each do |kind, mail|
        expect(mail.from).to eq(["info@be-my-style.jp"]), kind
        expect(mail.smtp_envelope_from).to eq("bounce@be-my-style.jp"), kind
        expect(mail.header["Return-Path"]).to be_nil, kind # 戻り先は MAIL FROM で渡し、ヘッダーには入れない
        expect(mail.delivery_method.settings).to include(address: "sv00000.xserver.example", port: 465, tls: true), kind
        expect(mail.message_id).to end_with("@be-my-style.com")
      end
      expect(MailDelivery.pluck(:kind)).to match_array(MailDeliverySuppressions::KINDS.keys)
    end

    it "認証・パスワード再設定・案内以外の通知・NAKAMA のメールは従来の経路のまま" do
      mails = send_other_mails

      expect(mails.size).to eq(4)
      mails.each do |mail|
        expect(gmail_route?(mail)).to be(true)
        expect(mail.header["X-BeMyStyle-Mail-Kind"]).to be_nil
      end
      expect(MailDelivery.count).to eq(0)
    end

    it "設定が欠けていれば案内は止めずに Gmail 経路で送る" do
      stub_settings("ANNOUNCEMENT_MAIL_RETURN_PATH" => "")

      mails = send_four_announcements

      expect(mails.size).to eq(4)
      expect(mails.values.map { |mail| gmail_route?(mail) }).to all(be(true))
    end
  end
end
