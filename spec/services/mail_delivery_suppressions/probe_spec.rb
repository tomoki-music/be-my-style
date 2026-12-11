require "rails_helper"

RSpec.describe MailDeliverySuppressions::Probe do
  before { ActionMailer::Base.deliveries.clear }

  it "運営ドメインのテスト用アドレスに案内メールと同じ印を付けて1通送り、送信記録を残す" do
    result = described_class.call("no-such-probe@be-my-style.jp")

    mail = ActionMailer::Base.deliveries.last
    expect(mail.to).to eq(["no-such-probe@be-my-style.jp"])
    expect(mail.message_id).to eq(result.message_id).and end_with("@be-my-style.com")
    expect(mail.header["X-BeMyStyle-Mail-Kind"].value).to eq("delivery_probe")
    expect(MailDelivery.find_by!(message_id: result.message_id)).to have_attributes(kind: "delivery_probe", customer_id: nil)
  end

  it "運営以外のドメイン・会員のアドレスには送らない" do
    member = FactoryBot.create(:customer)
    member.update_columns(email: "member-#{member.id}@be-my-style.jp")

    expect { described_class.call("someone@example.com") }.to raise_error(described_class::NotAllowed)
    expect { described_class.call("x@be-my-style.jp.example.com") }.to raise_error(described_class::NotAllowed)
    expect { described_class.call(member.email) }.to raise_error(described_class::NotAllowed)
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it "送信時点で拒否されたら例外になり、送信記録を残さない(配送通知は発生しない)" do
    allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::SMTPFatalError, "550 5.1.1 rejected")

    expect { described_class.call("no-such-probe@be-my-style.jp") }.to raise_error(Net::SMTPFatalError)
    expect(MailDelivery.count).to eq(0)
  end

  it "戻ってきた通知を取り込むと、配送確認テストとして照合できる(停止判定は案内メールと同じ)" do
    result = described_class.call("no-such-probe@be-my-style.jp")

    outcomes = MailDeliverySuppressions::DsnIngestor.call(build_dsn(message_id: result.message_id, recipient: "no-such-probe@be-my-style.jp"))

    expect(outcomes.map(&:outcome)).to eq([:recorded])
    expect(MailDeliveryFailure.last.mail_delivery.kind).to eq("delivery_probe")
  end

  describe "送信経路" do
    it "段階の設定が無ければ従来の Gmail 経路で送り、経路を gmail と返す" do
      stub_settings(announcement_route_settings(scope: nil))

      expect(described_class.call("no-such-probe@be-my-style.jp").route).to eq("gmail")
      expect(ActionMailer::Base.deliveries.last.smtp_envelope_from).to eq("from@example.com")
    end

    it "probe を指定し設定がそろっていれば、専用経路(Return-Path=専用受信箱)で送る" do
      stub_settings(announcement_route_settings(scope: "probe"))

      result = described_class.call("no-such-probe@be-my-style.jp")

      mail = ActionMailer::Base.deliveries.last
      expect(result.route).to eq("xserver")
      expect(mail.smtp_envelope_from).to eq("bounce@be-my-style.jp")
      expect(mail.from).to eq(["info@be-my-style.jp"])
    end

    it "専用経路を指定して設定が足りなければ、送信前に理由(キー名)を示して止める(Gmail で送らない)" do
      stub_settings(announcement_route_settings(scope: "probe").merge("ANNOUNCEMENT_SMTP_PASSWORD" => "",
                                                                       "ANNOUNCEMENT_MAIL_RETURN_PATH" => "bounce@example.com"))

      expect { described_class.call("no-such-probe@be-my-style.jp") }
        .to raise_error(described_class::RouteNotReady, /ANNOUNCEMENT_SMTP_PASSWORD\(未設定\).*ANNOUNCEMENT_MAIL_RETURN_PATH/)
      expect(ActionMailer::Base.deliveries).to be_empty
      expect(MailDelivery.count).to eq(0)
    end
  end
end
