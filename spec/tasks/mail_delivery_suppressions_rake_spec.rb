require "rails_helper"
require "rake"

RSpec.describe "mail_delivery_suppressions の rake タスク" do
  before(:all) do
    Rails.application.load_tasks if Rake::Task.tasks.none? { |task| task.name == "mail_delivery_suppressions:send_probe" }
  end

  let(:probe_address) { "no-such-probe@be-my-style.jp" }

  before { ActionMailer::Base.deliveries.clear }

  after do
    Rake::Task["mail_delivery_suppressions:send_probe"].reenable
    Rake::Task["mail_delivery_suppressions:status"].reenable
  end

  def send_probe
    Rake::Task["mail_delivery_suppressions:send_probe"].invoke(probe_address)
  end

  describe "send_probe" do
    before { stub_settings(announcement_route_settings(scope: "probe")) }

    it "送ったときは経路と Message-ID を表示する" do
      expect { send_probe }.to output(/\Aaccepted route=xserver message_id=\S+@be-my-style\.com token=\h+ sent_record=true$/).to_stdout
    end

    it "送信抑止が有効で停止中の宛先なら、SMTP に渡さず accepted と表示しない(終了コードも失敗)" do
      reach_suppression_by_three_failures!(probe_address)
      stub_settings("MAIL_DELIVERY_SUPPRESSION_ENFORCED" => "true")

      stdout = StringIO.new
      original_stdout = $stdout
      begin
        $stdout = stdout
        expect { send_probe }.to raise_error(SystemExit) { |error| expect(error.status).not_to eq(0) }
          .and output(/suppressed_before_send/).to_stderr
      ensure
        $stdout = original_stdout
      end
      expect(stdout.string).not_to include("accepted")
      expect(ActionMailer::Base.deliveries).to be_empty
      expect(MailDelivery.where(kind: "delivery_probe")).to be_empty
    end

    it "記録のみなら停止条件に達した宛先にも送り、accepted と表示する" do
      reach_suppression_by_three_failures!(probe_address)
      stub_settings("MAIL_DELIVERY_SUPPRESSION_ENFORCED" => nil)

      expect { send_probe }.to output(/\Aaccepted route=xserver/).to_stdout
      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[probe_address]])
    end

    it "専用経路を指定して設定が足りなければ、送信前に理由(キー名)を出して止める" do
      stub_settings("ANNOUNCEMENT_SMTP_ADDRESS" => "")

      expect { send_probe }.to raise_error(SystemExit).and output(/ANNOUNCEMENT_SMTP_ADDRESS\(未設定\)/).to_stderr
      expect(ActionMailer::Base.deliveries).to be_empty
    end
  end

  describe "status" do
    it "その実行環境のモード・送信経路・受信箱の設定の有無だけを表示し、値は出さない" do
      stub_settings(announcement_route_settings(scope: "announcements").merge(
                      "MAIL_DELIVERY_SUPPRESSION_ENFORCED" => "true",
                      "MAIL_SUPPRESSION_IMAP_HOST" => "imap.example.net", "MAIL_SUPPRESSION_IMAP_USER_NAME" => "bounce-box@example.net",
                      "MAIL_SUPPRESSION_IMAP_PASSWORD" => ""
                    ))

      expect { Rake::Task["mail_delivery_suppressions:status"].invoke }.to output(
        /\Amode=enforce sender_scope=announcements sender_ready=true inbox_configured=false inbox_missing=MAIL_SUPPRESSION_IMAP_PASSWORD$/
      ).to_stdout
      expect { Rake::Task["mail_delivery_suppressions:status"].tap(&:reenable).invoke }
        .not_to output(/sv00000|info@be-my-style|bounce@be-my-style|imap\.example|bounce-box|dummy/).to_stdout
    end
  end
end
