require "rails_helper"

# 音楽側の会員向けメールを MUSIC_MAIL_SENDER_ENABLED で BeMyStyle運営事務局 <info@be-my-style.jp> + XServer に切り替え、
# SMTP の認証情報は NAKAMA と同じ BUSINESS_SMTP_* を使うことを確認する。
RSpec.describe "音楽側のメールの送信元と送信経路", type: :mailer do
  include ActiveJob::TestHelper

  let(:sender) { create(:customer, name: "送信者") }
  let(:recipient) { create(:customer, name: "受信者", confirm_mail: true) }
  let(:smtp_values) do
    {
      "BUSINESS_SMTP_ADDRESS" => "sv00000.xserver.jp",
      "BUSINESS_SMTP_USER_NAME" => "info@be-my-style.jp",
      "BUSINESS_SMTP_PASSWORD" => "dummy-password"
    }
  end
  let(:music_values) { smtp_values.merge("MUSIC_MAIL_SENDER_ENABLED" => "true") }
  let(:devise_address) { Mail::Address.new(Devise.mailer_sender).address }

  def stub_values(values)
    allow(ENV).to receive(:[]).and_call_original
    values.each { |key, value| allow(ENV).to receive(:[]).with(key).and_return(value) }
  end

  def customer_mail(action, **extra)
    CustomerMailer.with(ac_customer: sender, ps_customer: recipient, **extra).public_send(action)
  end

  def music_mails
    community = create(:community, owner_id: sender.id)
    {
      create_follow_mail: customer_mail(:create_follow_mail),
      create_request_mail: customer_mail(:create_request_mail, community: community),
      contact_mail: ContactMailer.send_mail("お知らせ", "本文", community, Customer.where(id: recipient.id)),
      music_confirmation: Public::Mailer.confirmation_instructions(recipient, "dummy-token", brand: :music),
      music_reset_password: Public::Mailer.reset_password_instructions(recipient, "dummy-token", brand: :music)
    }
  end

  def expect_music_xserver(mail, label)
    expect(mail[:from].display_names).to eq(["BeMyStyle運営事務局"]), label
    expect(mail.from).to eq(["info@be-my-style.jp"]), label
    expect(mail.reply_to).to eq(["info@be-my-style.jp"]), label
    expect(mail.delivery_method.settings).to include(
      address: "sv00000.xserver.jp", port: 465, user_name: "info@be-my-style.jp", tls: true, openssl_verify_mode: "peer"
    ), label
  end

  def expect_legacy_route(mail, label)
    expect(mail.delivery_method.settings[:address]).not_to eq("sv00000.xserver.jp"), label
    expect(mail.from).not_to include("info@be-my-style.jp"), label
  end

  context "切り替えが有効で設定がそろっているとき" do
    before { stub_values(music_values) }

    it "音楽の通知・お知らせ・音楽側の確認/再設定メールを info@be-my-style.jp から XServer で送ること" do
      music_mails.each { |name, mail| expect_music_xserver(mail, name.to_s) }
    end

    it "deliver_later でもジョブ実行時に XServer の送信元・経路で送ること" do
      ActionMailer::Base.deliveries.clear
      perform_enqueued_jobs { customer_mail(:create_follow_mail).deliver_later }

      expect_music_xserver(ActionMailer::Base.deliveries.last, "deliver_later")
    end

    it "音楽側の画面からのパスワード再設定(Customer#send_devise_notification 経由)も XServer から送ること" do
      ActionMailer::Base.deliveries.clear
      Current.set(devise_mail_brand: Public::Mailer::MUSIC_BRAND) { recipient.send_reset_password_instructions }

      mail = ActionMailer::Base.deliveries.last
      expect_music_xserver(mail, "send_reset_password_instructions")
      # 認証メールは配信停止の対象にしない。
      expect(mail[MailDeliverySuppressions::KIND_HEADER]).to be_nil
    end

    it "画面の指定がない Devise のメール(学習・歌声など)は従来のままであること" do
      mail = Public::Mailer.reset_password_instructions(recipient, "dummy-token")

      expect(mail.from).to eq([devise_address])
      expect_legacy_route(mail, "devise_without_brand")
    end

    it "切り替えの対象は音楽側の会員向け Mailer だけであること" do
      expect([CustomerMailer, ContactMailer, AdminBulkMailer, EntryInvitationMailer, EventDeadlineReminderMailer].map(&:music_sender))
        .to all(be(true))
      expect(
        [LearningMailer, AdminNotificationMailer, BusinessProjectChatMailer, BusinessDirectMessageMailer,
         MailDeliveryProbeMailer].map(&:music_sender)
      ).to all(be(false))
    end

    it "NAKAMA の切り替えが無効なら、CustomerMailer のビジネス通知は XServer にしないこと" do
      mail = customer_mail(:business_follow_mail)

      expect(mail[:from].display_names).to eq(["NAKAMA運営事務局"])
      expect_legacy_route(mail, "business_follow_mail")
    end

    it "案内メールは SenderRoute が未設定なら音楽側の経路で送り、配信停止の印は付けること" do
      mail = customer_mail(:create_event_mail, event_id: create(:event, :event_with_songs, customer: sender).id)

      expect_music_xserver(mail, "create_event_mail")
      expect(mail[MailDeliverySuppressions::KIND_HEADER].value).to eq("event_announcement")
      expect(mail.smtp_envelope_from).to eq("info@be-my-style.jp")
    end

    it "案内メールは SenderRoute が有効ならそちらの経路と戻り先を優先すること" do
      stub_values(
        music_values.merge(
          "ANNOUNCEMENT_MAIL_SENDER_SCOPE" => "announcements",
          "ANNOUNCEMENT_SMTP_ADDRESS" => "sv11111.xserver.jp",
          "ANNOUNCEMENT_SMTP_USER_NAME" => "info@be-my-style.jp",
          "ANNOUNCEMENT_SMTP_PASSWORD" => "dummy-password",
          "ANNOUNCEMENT_MAIL_RETURN_PATH" => "bounce@be-my-style.jp"
        )
      )
      mail = customer_mail(:create_event_mail, event_id: create(:event, :event_with_songs, customer: sender).id)

      expect(mail.delivery_method.settings[:address]).to eq("sv11111.xserver.jp")
      expect(mail.smtp_envelope_from).to eq("bounce@be-my-style.jp")
      expect(mail.from).to eq(["info@be-my-style.jp"])
    end
  end

  context "切り替えが無効なとき" do
    before { stub_values(smtp_values.merge("MUSIC_MAIL_SENDER_ENABLED" => nil)) }

    it "音楽側のメールは従来のアドレス・経路のままであること" do
      mails = music_mails
      mails.each { |name, mail| expect_legacy_route(mail, name.to_s) }
      expect(mails[:create_follow_mail].from).to eq(["from@example.com"])
      expect(mails[:music_confirmation].from).to eq([devise_address])
    end
  end

  context "切り替えが有効でも設定が欠けているとき" do
    before { stub_values(music_values.merge("BUSINESS_SMTP_PASSWORD" => " ")) }

    it "個人の Gmail 経路へ戻さず、送信をエラーにしてキー名だけをログに出すこと" do
      allow(Rails.logger).to receive(:error)
      music_mails.each_key do |name|
        expect { music_mails[name].message }.to raise_error(MusicMail::SenderConfig::MisconfiguredError, /BUSINESS_SMTP_PASSWORD/), name.to_s
      end
      expect(Rails.logger).to have_received(:error).with(/missing=BUSINESS_SMTP_PASSWORD/).at_least(:once)
      expect(Rails.logger).not_to have_received(:error).with(/dummy-password/)
    end

    it "音楽側の画面からのパスワード再設定も送信エラーになり、Gmail で送らないこと" do
      ActionMailer::Base.deliveries.clear
      expect do
        Current.set(devise_mail_brand: Public::Mailer::MUSIC_BRAND) { recipient.send_reset_password_instructions }
      end.to raise_error(MusicMail::SenderConfig::MisconfiguredError)
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "deliver_later でもジョブ実行時にエラーになり、Gmail で送らないこと" do
      ActionMailer::Base.deliveries.clear
      # perform_enqueued_jobs はジョブ内の例外を Minitest::UnexpectedError で包むため、元の例外を確かめる。
      expect { perform_enqueued_jobs { customer_mail(:create_follow_mail).deliver_later } }
        .to raise_error { |error| expect(error.try(:error) || error).to be_a(MusicMail::SenderConfig::MisconfiguredError) }
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "案内メールは SenderRoute で送れるなら音楽側の設定不足に関係なく送れること" do
      stub_values(
        music_values.merge(
          "BUSINESS_SMTP_PASSWORD" => " ",
          "ANNOUNCEMENT_MAIL_SENDER_SCOPE" => "announcements",
          "ANNOUNCEMENT_SMTP_ADDRESS" => "sv11111.xserver.jp",
          "ANNOUNCEMENT_SMTP_USER_NAME" => "info@be-my-style.jp",
          "ANNOUNCEMENT_SMTP_PASSWORD" => "dummy-password",
          "ANNOUNCEMENT_MAIL_RETURN_PATH" => "bounce@be-my-style.jp"
        )
      )
      mail = customer_mail(:create_event_mail, event_id: create(:event, :event_with_songs, customer: sender).id)

      expect(mail.delivery_method.settings[:address]).to eq("sv11111.xserver.jp")
      expect(mail.smtp_envelope_from).to eq("bounce@be-my-style.jp")
    end
  end

  context "Devise のメールを deliver_later で送るとき" do
    before { stub_values(music_values) }

    it "音楽側の指定(brand)がジョブに引き継がれ、XServer の送信元・経路で送ること" do
      ActionMailer::Base.deliveries.clear
      perform_enqueued_jobs do
        Public::Mailer.reset_password_instructions(recipient, "dummy-token", brand: :music).deliver_later
      end

      expect_music_xserver(ActionMailer::Base.deliveries.last, "devise deliver_later")
    end
  end
end
