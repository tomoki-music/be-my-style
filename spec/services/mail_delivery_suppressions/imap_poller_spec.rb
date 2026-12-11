require "rails_helper"

# 手元の FakeImapServer(127.0.0.1)に実際の Net::IMAP で接続し、受信 → 照合 → 停止判定 → 配信判定までを通す。
# 宛先・受信箱はすべて example.com / example.net の架空アドレス。
RSpec.describe MailDeliverySuppressions::ImapPoller do
  let(:server) { FakeImapServer.new }
  let(:box_password) { "fake-box-pass-#{SecureRandom.hex(6)}" }
  let(:config) do
    MailDeliverySuppressions::InboxConfig.new(host: "127.0.0.1", port: server.port.to_s, user_name: "bounce-box@example.com",
                                              password: box_password, ssl: "false")
  end
  let(:target) { FactoryBot.create(:customer, name: "届かない人") }
  let(:other) { FactoryBot.create(:customer, name: "届く人") }
  let(:log) { StringIO.new }

  around do |example|
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)
    example.run
  ensure
    Rails.logger = original_logger
    server.stop
  end

  before { ActionMailer::Base.deliveries.clear }

  def poll(**options)
    described_class.call(config: config, **options)
  end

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

  def last_message_id_for(customer)
    MailDelivery.where(customer_id: customer.id).order(:id).last.message_id
  end

  # 案内を1通送り、その最終失敗の通知を受信箱に入れる。
  def deliver_and_bounce(customer, **options)
    send_bulk_mail(customer)
    server.add_message(build_dsn(message_id: last_message_id_for(customer), recipient: customer.email, **options))
  end

  def failures_for(customer)
    MailDeliveryFailure.where(email_digest: MailDeliverySuppressions.email_digest(customer.email)).count
  end

  def cursor
    MailDeliveryInboxCursor.find_by!(mailbox_key: config.mailbox_key)
  end

  describe "受信箱が未設定" do
    it "取り込まず、欠けている設定名だけをログに出し、案内メールは通常どおり送る" do
      result = described_class.call(config: MailDeliverySuppressions::InboxConfig.new(host: "", user_name: "", password: ""))

      expect(result.status).to eq(:not_configured)
      expect(MailDeliveryInboxCursor.count).to eq(0)
      expect(log.string).to include("MAIL_SUPPRESSION_IMAP_HOST", "MAIL_SUPPRESSION_IMAP_PASSWORD")

      send_bulk_mail(target)
      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[target.email]])
    end

    it "環境変数から読み、空文字・空白だけの値は未設定として扱う" do
      source = {
        "MAIL_SUPPRESSION_IMAP_HOST" => "imap.example.net", "MAIL_SUPPRESSION_IMAP_USER_NAME" => "bounce-box@example.net",
        "MAIL_SUPPRESSION_IMAP_PASSWORD" => "  "
      }
      blank_password = MailDeliverySuppressions::InboxConfig.from_env(source)
      expect(blank_password).not_to be_configured
      expect(blank_password.missing_keys).to eq(["MAIL_SUPPRESSION_IMAP_PASSWORD"])

      configured = MailDeliverySuppressions::InboxConfig.from_env(source.merge("MAIL_SUPPRESSION_IMAP_PASSWORD" => "x",
                                                                                "MAIL_SUPPRESSION_IMAP_SSL" => "false"))
      expect(configured).to be_configured
      expect(configured).to have_attributes(port: 993, mailbox: "INBOX")
      expect(configured.ssl?).to be(true) # TLS を切れるのはループバックだけ
      expect(configured.inspect).not_to include("bounce-box", "imap.example.net")
    end
  end

  describe "受信から配信判定まで" do
    it "遅延通知3回は0件、同じ最終失敗の再取得は1件、BeMyStyle 以外・構造化されていない・送信側の失敗は数えない" do
      send_bulk_mail(target)
      message_id = last_message_id_for(target)
      3.times { server.add_message(build_dsn(message_id: message_id, recipient: target.email, action: "delayed", status: "4.4.1")) }
      final = build_dsn(message_id: message_id, recipient: target.email)
      server.add_message(final)
      server.add_message(final)
      server.add_message(build_dsn(message_id: message_id, recipient: target.email, dsn_id: "second-notice"))
      server.add_message(build_dsn(message_id: "personal-1@mail.example.com", recipient: target.email))
      server.add_message(file_fixture("mail_delivery_suppressions/plain_text_bounce.eml").binread)
      send_bulk_mail(target)
      server.add_message(build_dsn(message_id: last_message_id_for(target), recipient: target.email, status: "5.7.1"))

      result = poll

      expect(result.status).to eq(:ok)
      expect(result.fetched).to eq(9)
      expect(result.counts).to eq(not_counted: 4, recorded: 1, duplicate: 2, unmatched: 1, not_dsn: 1)
      expect(failures_for(target)).to eq(1)
      expect(cursor.last_uid).to eq(9)
      expect(MailDeliverySuppressions.reached?(target.email)).to be(false)

      # 次の実行では新しい通知が無いので何も読まず、件数も増えない。
      again = poll
      expect([again.status, again.fetched]).to eq([:ok, 0])
      expect(failures_for(target)).to eq(1)
    end

    it "別々の3通の最終失敗で停止対象になり、抑止を有効にすると次の案内はその宛先にだけ送らない" do
      3.times { deliver_and_bounce(target) }
      send_bulk_mail(other) # 他の宛先への配信は成功していて、通知も来ない

      expect(poll.counts).to eq(recorded: 3)
      expect(MailDeliverySuppressions.reached?(target.email)).to be(true)

      enforce_mail_delivery_suppression!
      ActionMailer::Base.deliveries.clear
      target_recipient, other_recipient = send_bulk_mail(target, other)

      expect(ActionMailer::Base.deliveries.map(&:to)).to eq([[other.email]])
      expect(target_recipient).to be_skipped
      expect(other_recipient).to be_sent
    end

    it "読み取り専用(EXAMINE・BODY.PEEK[])で開き、受信箱のメールを消したり既読にしたりしない" do
      2.times { deliver_and_bounce(target) }

      poll

      commands = server.commands
      expect(commands).to include("EXAMINE INBOX")
      expect(commands.grep(/\AUID FETCH/)).to all(end_with("BODY.PEEK[]")) & have_attributes(size: 2)
      expect(commands.grep(/\A(SELECT|STORE|EXPUNGE|COPY|MOVE|DELETE)|UID (STORE|EXPUNGE|MOVE|COPY)/)).to be_empty
      expect(server.message_count).to eq(2)
    end

    it "ログに本文・メールアドレス・認証情報を出さない" do
      3.times { deliver_and_bounce(target) }
      server.drop_after_fetches = 2

      poll
      poll

      expect(log.string).to include("[MailDeliverySuppressions::ImapPoller]", "recorded=")
      expect(log.string).not_to include(target.email, "bounce-box@example.com", box_password, "Delivery Status Notification",
                                        last_message_id_for(target))
    end
  end

  # 本番 XServer で確認した挙動: 空の受信箱では EXAMINE が EXISTS=0 を返し、"UID SEARCH UID 1:*" は NO で拒否される
  # (UID SEARCH ALL は成功して0件)。
  describe "空の受信箱で範囲検索が拒否されるサーバー" do
    before { server.reject_range_search_when_empty! }

    it "EXISTS=0 なら範囲検索をせずに正常終了し、その後に届いた最初の通知を次回に1件取り込み、再実行しても二重計上しない" do
      empty = poll

      expect([empty.status, empty.fetched, empty.counts]).to eq([:ok, 0, {}])
      expect(cursor).to have_attributes(uidvalidity: 1001, last_uid: 0, last_error_class: nil, locked_until: nil,
                                        last_result: "status=ok fetched=0")
      expect(cursor.last_succeeded_at).to be_present
      expect(server.commands.grep(/\AUID SEARCH/)).to be_empty

      deliver_and_bounce(target)
      first = poll

      expect([first.status, first.fetched, first.counts]).to eq([:ok, 1, { recorded: 1 }])
      expect(cursor.last_uid).to eq(1)
      expect(failures_for(target)).to eq(1)

      again = poll
      expect([again.status, again.fetched]).to eq([:ok, 0])

      cursor.update_columns(last_uid: 0) # 位置の記録前に落ちて読み直す場合
      reread = poll
      expect(reread.counts).to eq(duplicate: 1)
      expect(failures_for(target)).to eq(1)
    end

    it "EXISTS が取得できなければ空と決めつけずに検索し、範囲検索が拒否されたら ALL で確かめて取り込み位置を進めない" do
      server.omit_exists!

      result = poll

      expect([result.status, result.fetched]).to eq([:ok, 0])
      expect(cursor).to have_attributes(last_uid: 0, last_error_class: nil, locked_until: nil)
      expect(server.commands.grep(/\AUID SEARCH/).size).to eq(2)
    end

    it "EXISTS が取得できなくても、メールがあれば従来どおり差分を取り込む" do
      server.omit_exists!
      deliver_and_bounce(target)

      result = poll

      expect([result.status, result.counts]).to eq([:ok, { recorded: 1 }])
      expect(cursor.last_uid).to eq(1)
    end

    it "受信箱が空の状態で作り直されて UIDVALIDITY が変わったら、位置を最初に戻して正常終了し、次の通知から読む" do
      2.times { deliver_and_bounce(target) }
      poll
      expect(cursor).to have_attributes(uidvalidity: 1001, last_uid: 2)

      server.recreate_mailbox!(uidvalidity: 2002, empty: true)
      result = poll

      expect([result.status, result.fetched]).to eq([:ok, 0])
      expect(cursor).to have_attributes(uidvalidity: 2002, last_uid: 0, last_error_class: nil)
      expect(failures_for(target)).to eq(2)

      deliver_and_bounce(target)
      expect(poll.counts).to eq(recorded: 1)
      expect(cursor).to have_attributes(uidvalidity: 2002, last_uid: 1)
      expect(failures_for(target)).to eq(3)
    end
  end

  # 本番 XServer で確認した挙動: EXISTS=1 でも "UID SEARCH UID 1:*" は NO で拒否され、UID SEARCH ALL は成功する。
  describe "メールがあっても範囲検索が拒否されるサーバー" do
    before { server.reject_range_search! }

    it "ALL に切り替えて未処理の1件を記録し、再実行しても増えない" do
      deliver_and_bounce(target)

      first = poll

      expect([first.status, first.fetched, first.counts]).to eq([:ok, 1, { recorded: 1 }])
      expect(cursor).to have_attributes(last_uid: 1, last_error_class: nil)
      expect(failures_for(target)).to eq(1)
      expect(server.commands.grep(/\AUID SEARCH/).last).to include("ALL")

      again = poll

      expect([again.status, again.fetched]).to eq([:ok, 0])
      expect(cursor.last_uid).to eq(1)
      expect(failures_for(target)).to eq(1)
    end

    it "ALL も拒否されたら error で終え、取り込み位置を進めない" do
      server.reject_all_search!
      deliver_and_bounce(target)

      result = poll

      expect(result.status).to eq(:error)
      expect(cursor).to have_attributes(last_uid: 0, last_error_class: "Net::IMAP::NoResponseError", locked_until: nil)
      expect(failures_for(target)).to eq(0)
    end
  end

  describe "取りこぼし・二重加算を起こさない" do
    it "通信が途中で切れたら取り込み済みの位置で止まり、次の実行で続きから読む" do
      3.times { deliver_and_bounce(target) }
      server.drop_after_fetches = 1

      first = poll
      expect(first.status).to eq(:error)
      expect(first.counts).to eq(recorded: 1)
      expect(cursor).to have_attributes(last_uid: 1, last_error_class: "EOFError", locked_until: nil)
      expect(failures_for(target)).to eq(1)

      second = poll
      expect(second.status).to eq(:ok)
      expect(second.counts).to eq(recorded: 2)
      expect(cursor).to have_attributes(last_uid: 3, last_error_class: nil)
      expect(failures_for(target)).to eq(3)
      expect(MailDeliverySuppressions.reached?(target.email)).to be(true)
    end

    it "取り込み位置を記録する前に落ちて同じ通知を読み直しても(ジョブの再実行)、件数は増えない" do
      2.times { deliver_and_bounce(target) }
      poll
      cursor.update_columns(last_uid: 0) # 位置の記録前に落ちた状態

      result = poll

      expect(result.counts).to eq(duplicate: 2)
      expect(failures_for(target)).to eq(2)
      expect(MailDeliverySuppressions.reached?(target.email)).to be(false)
    end

    it "取り込み中に失敗の記録が落ちたら位置を進めず、次の実行でその通知から取り込み直す" do
      deliver_and_bounce(target)
      allow(MailDeliverySuppressions::Evaluator).to receive(:call).and_raise(ActiveRecord::StatementInvalid, "deadlock")

      expect(poll.status).to eq(:error)
      expect(cursor.last_uid).to eq(0)
      expect(failures_for(target)).to eq(0) # 失敗の記録と判定は一緒に取り消される

      allow(MailDeliverySuppressions::Evaluator).to receive(:call).and_call_original
      expect(poll.counts).to eq(recorded: 1)
      expect(failures_for(target)).to eq(1)
    end

    it "別の実行が処理中なら読まず、EC2 停止などで残った期限切れの印は次の実行が引き継ぐ" do
      deliver_and_bounce(target)
      MailDeliveryInboxCursor.for_key(config.mailbox_key).update_columns(locked_until: 5.minutes.from_now, lock_token: "other")

      expect(poll.status).to eq(:locked)
      expect(failures_for(target)).to eq(0)

      # 夜間停止で処理中の印が解放されないまま朝を迎えた。
      cursor.update_columns(locked_until: 1.minute.ago)
      expect(poll.counts).to eq(recorded: 1)
      expect(cursor.lock_token).to be_nil
    end

    describe "処理期限を過ぎて次の実行が引き継いだ後に、古い実行が遅れて終わる" do
      # 古い実行(A)が1通目を取り込む直前に止まっている間に、期限が切れて新しい実行(B)が引き継ぐ。
      def stall_first_ingest(&takeover)
        calls = 0
        allow(MailDeliverySuppressions::DsnIngestor).to receive(:call).and_wrap_original do |original, raw|
          calls += 1
          takeover.call if calls == 1
          original.call(raw)
        end
      end

      it "新しい実行が処理中なら、その処理中の印・取り込み位置・結果を書き換えない" do
        3.times { deliver_and_bounce(target) }
        b_token = nil
        stall_first_ingest do
          cursor.update_columns(locked_until: 1.minute.ago) # A の期限切れ
          b_token = cursor.acquire(lease: described_class::LEASE)
          cursor.advance!(b_token, 3, lease: described_class::LEASE)
          cursor.update_columns(last_result: "B の途中経過")
        end
        result_a = poll
        after_a = cursor.attributes.slice("lock_token", "locked_until", "last_uid", "last_result", "last_error_class")

        expect(result_a.status).to eq(:lease_lost)
        expect(after_a).to eq("lock_token" => b_token, "locked_until" => after_a["locked_until"], "last_uid" => 3,
                               "last_result" => "B の途中経過", "last_error_class" => nil)
        expect(cursor.locked_until).to be > Time.current
        # A が取り込んだ1通目は B が読み直しても増えない。
        expect(failures_for(target)).to eq(1)
      end

      it "新しい実行が先に終わっていても、古い実行が取り込み位置を戻したりエラーを残したりしない" do
        3.times { deliver_and_bounce(target) }
        result_b = nil
        stall_first_ingest do
          cursor.update_columns(locked_until: 1.minute.ago)
          result_b = poll
        end

        result_a = poll

        expect(result_b.status).to eq(:ok)
        expect(result_a.status).to eq(:lease_lost)
        expect(cursor).to have_attributes(last_uid: 3, lock_token: nil, locked_until: nil, last_error_class: nil)
        expect(cursor.last_result).to eq(result_b.summary)
        expect(failures_for(target)).to eq(3)
        expect(MailDeliverySuppressions.reached?(target.email)).to be(true)
      end
    end

    it "配送通知ではないメールや解析できない1通が混ざっても、後続の正しい通知を取り込む" do
      server.add_message("\xFF\xFE\x00garbage\r\n\r\n\x00\x01".b)
      server.add_message("Content-Type: multipart/report; report-type=delivery-status; boundary=\"x\"\r\n\r\n--x\r\n" \
                         "Content-Type: message/delivery-status\r\n\r\nReporting-MTA: dns; broken\r\n") # 宛先の欄が無い・途中で切れている
      server.add_message("From: someone@example.net\r\nTo: bounce-box@example.com\r\nSubject: hello\r\n\r\nただのメール\r\n")
      server.add_message(file_fixture("mail_delivery_suppressions/plain_text_bounce.eml").binread)
      3.times { deliver_and_bounce(target) }

      result = poll

      expect(result.status).to eq(:ok)
      expect(result.counts).to eq(not_dsn: 4, recorded: 3)
      expect(cursor.last_uid).to eq(7)
      expect(MailDeliverySuppressions.reached?(target.email)).to be(true)
    end

    it "停止中に届いた通知は、次の実行でまとめて読む(1回に読む上限を超えた分も次回に読む)" do
      deliver_and_bounce(target)
      poll

      # EC2 停止中も通知は受信箱に届き続ける。
      2.times { deliver_and_bounce(target) }
      deliver_and_bounce(other, status: "4.2.2", action: "delayed")

      first = poll(batch_size: 2)
      second = poll(batch_size: 2)

      expect([first.fetched, second.fetched]).to eq([2, 1])
      expect(cursor.last_uid).to eq(4)
      expect(failures_for(target)).to eq(3)
      expect(failures_for(other)).to eq(0)
    end

    it "受信箱が作り直されて UIDVALIDITY が変わったら最初から読み直すが、件数は増えない" do
      2.times { deliver_and_bounce(target) }
      poll
      server.recreate_mailbox!(uidvalidity: 2002)

      result = poll

      expect(result.counts).to eq(duplicate: 2)
      expect(cursor).to have_attributes(uidvalidity: 2002, last_uid: 2)
      expect(failures_for(target)).to eq(2)
    end

    it "管理者が解除した後に過去の通知を取り込み直しても再停止しない" do
      3.times { deliver_and_bounce(target) }
      poll
      MailDeliverySuppression.for_email(target.email).release!(FactoryBot.create(:admin))

      cursor.update_columns(last_uid: 0)
      expect(poll.counts).to eq(duplicate: 3)
      server.recreate_mailbox!(uidvalidity: 3003)
      expect(poll.counts).to eq(duplicate: 3)

      expect(MailDeliverySuppressions.reached?(target.email)).to be(false)
      expect(MailDeliverySuppression.for_email(target.email)).to be_released
    end
  end
end
