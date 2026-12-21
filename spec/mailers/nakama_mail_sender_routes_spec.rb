require "rails_helper"

# PR #226 の切り替え(info@be-my-style.jp + XServer SMTP)が、その後に追加された NAKAMA のメール
# (スレッド投稿・メンション、個別メッセージ、NAKAMA の画面から送る確認・パスワード再設定)にも効き、
# 音楽側の Devise のメールは従来の送信元・経路のままであることを確認する。
RSpec.describe "NAKAMA のメールの送信元と送信経路", type: :mailer do
  include ActiveJob::TestHelper

  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:sender) { create(:customer, name: "送信者", domain_name: "business") }
  let(:recipient) { create(:customer, name: "受信者", domain_name: "business", confirm_mail: true) }
  let(:community) { create(:community, owner_id: sender.id, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: sender, title: "新サービス企画") }
  let(:thread_record) { ProjectThread.create!(project: project, customer: sender, title: "デザイン相談") }
  let(:project_chat) { ProjectChat.create!(project: project, project_thread: thread_record, customer: sender, body: "ラフ案です") }
  let(:business_env) do
    {
      "BUSINESS_MAIL_SENDER_ENABLED" => "true",
      "BUSINESS_SMTP_ADDRESS" => "sv00000.xserver.jp",
      "BUSINESS_SMTP_USER_NAME" => "info@be-my-style.jp",
      "BUSINESS_SMTP_PASSWORD" => "dummy-password"
    }
  end
  let(:devise_address) { Mail::Address.new(Devise.mailer_sender).address }

  def stub_env(values)
    allow(ENV).to receive(:[]).and_call_original
    values.each { |key, value| allow(ENV).to receive(:[]).with(key).and_return(value) }
  end

  def thread_post_mail
    allow_any_instance_of(Customer).to receive(:business_project_notification_recipient?).and_return(true)
    notification = Notification.create!(
      visitor: sender, visited: recipient, action: "project_message",
      community_id: community.id, project_id: project.id, project_chat_id: project_chat.id
    )
    BusinessProjectChatMailer.with(notification_id: notification.id).thread_post_mail
  end

  def direct_message_mail
    BusinessDirectConversation.find_or_start!(sender, recipient)
    allow(Business::DirectMessages::Policy).to receive(:can_post?).and_return(true)
    notification = Notification.create!(visitor: sender, visited: recipient, action: Notification::BUSINESS_DIRECT_MESSAGE_ACTION)
    BusinessDirectMessageMailer.with(notification_id: notification.id).new_message_mail
  end

  def nakama_mails
    {
      thread_post_mail: thread_post_mail,
      new_message_mail: direct_message_mail,
      business_confirmation: Public::Mailer.confirmation_instructions(recipient, "dummy-token", brand: :business),
      business_reset_password: Public::Mailer.reset_password_instructions(recipient, "dummy-token", brand: :business)
    }
  end

  def expect_xserver(mail, label)
    expect(mail[:from].display_names).to eq(["NAKAMA運営事務局"]), label
    expect(mail.from).to eq(["info@be-my-style.jp"]), label
    # 通知は Reply-To なし(返信は From に届く)。Devise のメールは Reply-To を From にそろえる。
    expect(mail.reply_to).to(satisfy { |reply_to| reply_to.nil? || reply_to == ["info@be-my-style.jp"] }, label)
    expect(mail.delivery_method.settings).to include(
      address: "sv00000.xserver.jp", port: 465, tls: true, openssl_verify_mode: "peer"
    ), label
  end

  def expect_legacy_route(mail, label)
    expect(mail.delivery_method.settings).not_to include(:tls), label
    expect(mail.delivery_method.settings[:address]).not_to eq("sv00000.xserver.jp"), label
  end

  context "切り替えが有効で設定がそろっているとき" do
    before { stub_env(business_env) }

    it "スレッド投稿・個別メッセージ・NAKAMA の確認/再設定メールは NAKAMA運営事務局 <info@be-my-style.jp> で XServer から送ること" do
      nakama_mails.each { |name, mail| expect_xserver(mail, name.to_s) }
    end

    it "メンションの通知も同じ送信元・経路で、件名はメンション用であること" do
      ProjectChatMention.create!(project_chat: project_chat, customer: recipient)
      mail = thread_post_mail

      expect(mail.subject).to eq("プロジェクトのスレッドであなたがメンションされました")
      expect_xserver(mail, "mention")
    end

    it "件名・宛先・NAKAMA 向けの本文は変わらないこと" do
      mails = nakama_mails

      expect(mails[:new_message_mail].subject).to eq("【NAKAMA】送信者さんから個別メッセージが届きました")
      expect(mails[:business_confirmation].subject).to eq("【NAKAMA】メールアドレスの確認")
      expect(mails[:business_reset_password].subject).to eq("【NAKAMA】パスワードの再設定")
      expect(mails.values.map(&:to)).to all(eq([recipient.email]))
      expect(mails[:business_confirmation].header["brand"]).to be_nil
    end

    it "deliver_later でもジョブ実行時に XServer の送信元・経路で送ること" do
      allow_any_instance_of(Customer).to receive(:business_project_notification_recipient?).and_return(true)
      notification = Notification.create!(
        visitor: sender, visited: recipient, action: "project_message",
        community_id: community.id, project_id: project.id, project_chat_id: project_chat.id
      )
      ActionMailer::Base.deliveries.clear

      perform_enqueued_jobs do
        BusinessProjectChatMailer.with(notification_id: notification.id).thread_post_mail.deliver_later
        CustomerMailer.with(ac_customer: sender, ps_customer: recipient).business_follow_mail.deliver_later
      end

      expect(ActionMailer::Base.deliveries.size).to eq(2)
      ActionMailer::Base.deliveries.each { |mail| expect_xserver(mail, mail.subject) }
    end

    it "NAKAMA の画面からのパスワード再設定(Customer#send_devise_notification 経由)も XServer から送ること" do
      ActionMailer::Base.deliveries.clear
      Current.set(devise_mail_brand: Public::Mailer::BUSINESS_BRAND) { recipient.send_reset_password_instructions }

      expect_xserver(ActionMailer::Base.deliveries.last, "send_reset_password_instructions")
    end

    it "音楽側の確認・パスワード再設定メールは従来の送信元・経路のままであること" do
      mails = {
        confirmation: Public::Mailer.confirmation_instructions(recipient, "dummy-token"),
        reset_password: Public::Mailer.reset_password_instructions(recipient, "dummy-token")
      }
      mails.each do |name, mail|
        expect(mail.from).to eq([devise_address]), name.to_s
        expect(mail[:from].display_names.compact).not_to include("NAKAMA運営事務局"), name.to_s
        expect_legacy_route(mail, name.to_s)
      end

      ActionMailer::Base.deliveries.clear
      recipient.send_reset_password_instructions
      expect(ActionMailer::Base.deliveries.last.from).to eq([devise_address])
      expect_legacy_route(ActionMailer::Base.deliveries.last, "music send_reset_password_instructions")
    end

    it "音楽の通知は従来の送信元・経路のままであること" do
      mail = CustomerMailer.with(ac_customer: sender, ps_customer: recipient).create_follow_mail

      expect(mail[:from].display_names).to eq(["BeMyStyle運営事務局"])
      expect(mail.from).to eq(["from@example.com"])
      expect_legacy_route(mail, "create_follow_mail")
    end
  end

  context "NAKAMA 専用の送信元が有効なとき" do
    let(:nakama_env) do
      business_env.merge(
        "MUSIC_MAIL_SENDER_ENABLED" => "true",
        "NAKAMA_MAIL_SENDER_ENABLED" => "true",
        "NAKAMA_SMTP_ADDRESS" => "sv11111.xserver.jp",
        "NAKAMA_SMTP_USER_NAME" => "nakama@be-my-style.jp",
        "NAKAMA_SMTP_PASSWORD" => "dummy-nakama-password"
      )
    end

    before { stub_env(nakama_env) }

    it "通知・確認・パスワード再設定を NAKAMA運営事務局 <nakama@be-my-style.jp> で専用 SMTP から送り、Reply-To もそろえること" do
      mails = nakama_mails.merge(
        follow_mail: CustomerMailer.with(ac_customer: sender, ps_customer: recipient).business_follow_mail
      )
      mails.each do |name, mail|
        expect(mail[:from].display_names).to eq(["NAKAMA運営事務局"]), name.to_s
        expect(mail.from).to eq(["nakama@be-my-style.jp"]), name.to_s
        expect(mail.reply_to).to eq(["nakama@be-my-style.jp"]), name.to_s
        expect(mail.delivery_method.settings).to include(
          address: "sv11111.xserver.jp", user_name: "nakama@be-my-style.jp", password: "dummy-nakama-password"
        ), name.to_s
      end
    end

    it "deliver_later でもジョブ実行時に NAKAMA 専用の SMTP で送ること" do
      ActionMailer::Base.deliveries.clear

      perform_enqueued_jobs do
        CustomerMailer.with(ac_customer: sender, ps_customer: recipient).business_follow_mail.deliver_later
      end

      mail = ActionMailer::Base.deliveries.last
      expect(mail.from).to eq(["nakama@be-my-style.jp"])
      expect(mail.delivery_method.settings).to include(address: "sv11111.xserver.jp", user_name: "nakama@be-my-style.jp")
    end

    it "音楽側は従来どおり BUSINESS_SMTP_*(info@be-my-style.jp)で送ること" do
      mails = [
        CustomerMailer.with(ac_customer: sender, ps_customer: recipient).create_follow_mail,
        Public::Mailer.reset_password_instructions(recipient, "dummy-token", brand: :music)
      ]
      mails.each do |mail|
        expect(mail.from).to eq(["info@be-my-style.jp"])
        expect(mail.delivery_method.settings).to include(address: "sv00000.xserver.jp", user_name: "info@be-my-style.jp")
      end
    end
  end

  context "NAKAMA 専用を有効にしたが設定が欠けているとき" do
    before { stub_env(business_env.merge("NAKAMA_MAIL_SENDER_ENABLED" => "true")) }

    it "info@ や Gmail へ戻さず、送信をエラーにしてキー名だけをログに出すこと" do
      allow(Rails.logger).to receive(:error)
      nakama_mails.each do |name, mail|
        expect { mail.message }.to raise_error(BusinessMail::SenderConfig::MisconfiguredError, /NAKAMA_SMTP_ADDRESS/), name.to_s
      end
      expect(Rails.logger).to have_received(:error).with(/missing=NAKAMA_SMTP_ADDRESS,NAKAMA_SMTP_USER_NAME,NAKAMA_SMTP_PASSWORD/).at_least(:once)
      expect(Rails.logger).not_to have_received(:error).with(/dummy-password|info@be-my-style\.jp/)
    end

    it "deliver_later でもジョブ実行時にエラーになり、送らないこと" do
      ActionMailer::Base.deliveries.clear
      allow(Rails.logger).to receive(:error)
      expect do
        perform_enqueued_jobs { CustomerMailer.with(ac_customer: sender, ps_customer: recipient).business_follow_mail.deliver_later }
      end.to raise_error { |error| expect(error.try(:error) || error).to be_a(BusinessMail::SenderConfig::MisconfiguredError) }
      expect(ActionMailer::Base.deliveries).to be_empty
    end
  end

  context "切り替えが無効なとき" do
    before { stub_env("BUSINESS_MAIL_SENDER_ENABLED" => nil) }

    it "表示名だけ NAKAMA運営事務局 にし、アドレスと経路は従来どおりであること" do
      mails = nakama_mails
      expect(mails[:thread_post_mail].from).to eq(["from@example.com"])
      expect(mails[:new_message_mail].from).to eq(["from@example.com"])
      expect(mails[:business_confirmation].from).to eq([devise_address])
      expect(mails[:business_reset_password].from).to eq([devise_address])
      mails.each do |name, mail|
        expect(mail[:from].display_names).to eq(["NAKAMA運営事務局"]), name.to_s
        expect_legacy_route(mail, name.to_s)
      end
    end
  end

  context "切り替えが有効でも設定が欠けているとき" do
    before { stub_env(business_env.merge("BUSINESS_SMTP_PASSWORD" => " ")) }

    it "通知を止めず、従来のアドレス・経路で作ること" do
      nakama_mails.each do |name, mail|
        expect(mail.message).to be_a(Mail::Message), name.to_s
        expect(mail.from).not_to include("info@be-my-style.jp"), name.to_s
        expect_legacy_route(mail, name.to_s)
      end
    end
  end
end
