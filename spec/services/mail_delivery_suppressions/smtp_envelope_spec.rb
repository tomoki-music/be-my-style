require "rails_helper"

# 送信経路の設定が、実際の SMTP 通信のエンベロープ(MAIL FROM = 配送通知の戻り先 / RCPT TO = 宛先)まで届くことを、
# 手元の FakeSmtpServer(127.0.0.1)に実際の Net::SMTP で送って確かめる。外部の SMTP には接続しない。
# 専用経路の SMTP 接続先だけを FakeSmtpServer に向け、From・MAIL FROM・宛先の決め方は本番と同じ処理を通す。
RSpec.describe "案内メールの SMTP エンベロープ(配送通知の戻り先)" do
  let(:server) { FakeSmtpServer.new }
  let(:probe_address) { "no-such-probe@be-my-style.jp" }

  around do |example|
    original_method = ActionMailer::Base.delivery_method
    original_settings = ActionMailer::Base.smtp_settings
    ActionMailer::Base.delivery_method = :smtp
    # 従来経路(Gmail)の接続先も手元のサーバーに向ける。
    ActionMailer::Base.smtp_settings = server.smtp_settings
    example.run
  ensure
    ActionMailer::Base.delivery_method = original_method
    ActionMailer::Base.smtp_settings = original_settings
    server.stop
  end

  before do
    allow_any_instance_of(MailDeliverySuppressions::SenderRoute).to receive(:smtp_settings).and_return(server.smtp_settings)
  end

  def header_lines(data)
    data.split("\r\n\r\n", 2).first
  end

  context "probe(確認メールだけ専用経路)" do
    before { stub_settings(announcement_route_settings(scope: "probe")) }

    it "確認メールの MAIL FROM は専用箱、RCPT TO は指定したテスト宛先だけになり、Return-Path ヘッダーは付けない" do
      result = MailDeliverySuppressions::Probe.call(probe_address)

      expect(result).to be_accepted
      expect(result.route).to eq("xserver")
      expect(server.transactions.size).to eq(1)
      transaction = server.transactions.first
      expect(transaction.mail_from).to eq("bounce@be-my-style.jp")
      expect(transaction.rcpt_to).to eq([probe_address])
      headers = header_lines(transaction.data)
      expect(headers).to match(/^From: .*<info@be-my-style\.jp>\r?$/)
      expect(headers).to include("Message-ID: <#{result.message_id}>")
      expect(headers).not_to match(/^Return-Path:/i)
      expect(MailDelivery.find_by!(message_id: result.message_id)).to have_attributes(kind: "delivery_probe")
    end

    it "案内4種はまだ従来経路(MAIL FROM は従来の From)のまま" do
      sender = FactoryBot.create(:customer)
      recipient = FactoryBot.create(:customer)
      recipient.update_columns(email: "member-#{recipient.id}@example.com")
      event = FactoryBot.create(:event, :event_with_songs, customer: sender)

      CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).create_event_mail.deliver_now

      expect(server.transactions.map(&:mail_from)).to eq(["from@example.com"])
      expect(server.transactions.map(&:rcpt_to)).to eq([[recipient.email]])
    end

    it "SMTP が RCPT TO を拒否したら例外になり、送信記録を残さない(配送通知は発生しない)" do
      server.reject_rcpt = true

      expect { MailDeliverySuppressions::Probe.call(probe_address) }.to raise_error(Net::SMTPFatalError)
      expect(server.transactions).to be_empty
      expect(MailDelivery.count).to eq(0)
    end
  end

  context "announcements(案内4種を専用経路)" do
    before { stub_settings(announcement_route_settings(scope: "announcements")) }

    it "案内の MAIL FROM は専用箱、RCPT TO はその1人だけ" do
      sender = FactoryBot.create(:customer)
      recipient = FactoryBot.create(:customer)
      recipient.update_columns(email: "member-#{recipient.id}@example.com")
      event = FactoryBot.create(:event, :event_with_songs, customer: sender)

      CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).create_event_mail.deliver_now

      expect(server.transactions.map(&:mail_from)).to eq(["bounce@be-my-style.jp"])
      expect(server.transactions.map(&:rcpt_to)).to eq([[recipient.email]])
    end
  end

  context "既定(段階の設定なし)" do
    before { stub_settings(announcement_route_settings(scope: nil)) }

    it "確認メールは従来経路で送り、MAIL FROM は従来の From のまま(専用箱にはならない)" do
      result = MailDeliverySuppressions::Probe.call(probe_address)

      expect(result.route).to eq("gmail")
      expect(server.transactions.map(&:mail_from)).to eq(["from@example.com"])
      expect(server.transactions.map(&:rcpt_to)).to eq([[probe_address]])
    end
  end
end
