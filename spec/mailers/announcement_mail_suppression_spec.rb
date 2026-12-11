require "rails_helper"

# 配信停止は案内メールだけに効き、認証・パスワード再設定・通常の通知・アプリ内通知は止めない。
RSpec.describe "案内メールの配信停止(メーラー)", type: :mailer do
  let(:sender) { FactoryBot.create(:customer) }
  let(:recipient) { FactoryBot.create(:customer) }
  let(:event) { FactoryBot.create(:event, :event_with_songs, customer: sender) }

  def suppress!(customer)
    MailDeliverySuppression.create!(email_digest: MailDeliverySuppressions.email_digest(customer.email), customer: customer,
                                    reason: "テスト", suppressed_at: Time.current)
  end

  before do
    ActionMailer::Base.deliveries.clear
    enforce_mail_delivery_suppression!
  end

  it "イベント案内は、送信直前(予約済み・再実行を含む)に停止中なら送らず、送信記録も残さない" do
    suppress!(recipient)

    CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).create_event_mail.deliver_now

    expect(ActionMailer::Base.deliveries).to be_empty
    expect(MailDelivery.count).to eq(0)
  end

  it "停止中でなければイベント案内を送り、送信記録を残す" do
    CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).create_event_mail.deliver_now

    expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[recipient.email]])
    expect(MailDelivery.last).to have_attributes(kind: "event_announcement", customer_id: recipient.id,
                                                 mail_ref: "event_announcement/event-#{event.id}")
  end

  it "認証メール・パスワード再設定・案内以外の通知は、停止中でも送る" do
    recipient.update_columns(confirmed_at: nil)
    suppress!(recipient)

    recipient.send_confirmation_instructions
    recipient.send_reset_password_instructions
    CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).join_event_mail.deliver_now

    expect(ActionMailer::Base.deliveries.size).to eq(3)
    expect(ActionMailer::Base.deliveries.map(&:to).uniq).to eq([[recipient.email]])
  end

  it "解除済みのアドレスには案内を送る" do
    suppress!(recipient).release!(nil)

    CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).create_event_mail.deliver_now

    expect(ActionMailer::Base.deliveries.size).to eq(1)
  end

  context "記録のみ(送信抑止を有効にしていない既定の状態)" do
    before { allow(MailDeliverySuppressions).to receive(:enforced?).and_call_original }

    it "3通の最終失敗で停止条件に達した宛先にもイベント案内を送り、送信記録も残す" do
      reach_suppression_by_three_failures!(recipient.email)
      expect(MailDeliverySuppressions.enforced?).to be(false)

      CustomerMailer.with(ac_customer: sender, ps_customer: recipient, event_id: event.id).create_event_mail.deliver_now

      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[recipient.email]])
      expect(MailDelivery.last).to have_attributes(kind: "event_announcement", customer_id: recipient.id)
      expect(MailDeliverySuppressions.reached?(recipient.email)).to be(true)
      expect(MailDeliverySuppressions.suppressed?(recipient.email)).to be(false)
    end
  end
end
