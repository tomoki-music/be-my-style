require_relative "../../lib/migration_lock_wait_timeout"

class CreateMailDeliverySuppressionTables < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # 案内メール(イベント案内・一斉配信・締め切りリマインド・エントリー依頼)の配信停止に使う4つの表。
  # メールアドレスそのものは保存せず、照合用の HMAC(email_digest)だけを持つ。
  #   mail_deliveries:            BeMyStyle が実際に送った案内メール1通 = 1行(Message-ID で配送通知と照合する)
  #   mail_delivery_failures:     宛先側の理由で最終失敗した1通 = 1行((email_digest, mail_ref) で一意。再取り込み・再試行は増えない)
  #   mail_delivery_suppressions: アドレスごとの配信停止状態(email_digest で一意)
  #   mail_delivery_inbox_cursors: 配送通知の受信箱(IMAP)をどこまで取り込んだか(UIDVALIDITY と最後の UID)
  # 新しい表を作るだけで既存の表は変更しない。途中で失敗しても再実行できるよう、有無を確認してから作る。
  def up
    unless table_exists?(:mail_deliveries)
      create_table :mail_deliveries do |t|
        t.string :message_id, null: false
        t.string :email_digest, null: false
        t.bigint :customer_id
        t.string :kind, null: false
        t.string :mail_ref, null: false
        t.datetime :sent_at, null: false
        t.timestamps
      end
    end
    add_index :mail_deliveries, :message_id, unique: true unless index_exists?(:mail_deliveries, :message_id)
    add_index :mail_deliveries, [:email_digest, :sent_at] unless index_exists?(:mail_deliveries, [:email_digest, :sent_at])
    add_index :mail_deliveries, :customer_id unless index_exists?(:mail_deliveries, :customer_id)
    add_foreign_key :mail_deliveries, :customers, on_delete: :nullify unless foreign_key_exists?(:mail_deliveries, :customers)

    unless table_exists?(:mail_delivery_failures)
      create_table :mail_delivery_failures do |t|
        t.bigint :mail_delivery_id, null: false
        t.string :email_digest, null: false
        t.string :mail_ref, null: false
        t.string :status_code, null: false
        t.datetime :failed_at, null: false
        t.timestamps
      end
    end
    unless index_exists?(:mail_delivery_failures, [:email_digest, :mail_ref])
      add_index :mail_delivery_failures, [:email_digest, :mail_ref], unique: true
    end
    add_index :mail_delivery_failures, :mail_delivery_id unless index_exists?(:mail_delivery_failures, :mail_delivery_id)
    unless foreign_key_exists?(:mail_delivery_failures, :mail_deliveries)
      add_foreign_key :mail_delivery_failures, :mail_deliveries, on_delete: :cascade
    end

    unless table_exists?(:mail_delivery_suppressions)
      create_table :mail_delivery_suppressions do |t|
        t.string :email_digest, null: false
        t.bigint :customer_id
        t.integer :status, null: false, default: 0
        t.string :reason, null: false
        t.string :last_status_code
        t.integer :failure_count, null: false, default: 0
        t.datetime :last_failed_at
        t.datetime :suppressed_at, null: false
        t.datetime :released_at
        t.bigint :released_by_admin_id
        # 解除した時刻。これより前に送ったメールの失敗は、次の停止判定に数えない。
        t.datetime :count_from
        t.timestamps
      end
    end
    unless index_exists?(:mail_delivery_suppressions, :email_digest)
      add_index :mail_delivery_suppressions, :email_digest, unique: true
    end
    add_index :mail_delivery_suppressions, :customer_id unless index_exists?(:mail_delivery_suppressions, :customer_id)
    unless foreign_key_exists?(:mail_delivery_suppressions, :customers)
      add_foreign_key :mail_delivery_suppressions, :customers, on_delete: :nullify
    end

    unless table_exists?(:mail_delivery_inbox_cursors)
      create_table :mail_delivery_inbox_cursors do |t|
        # 接続先・ユーザー・フォルダから作る照合用の値(アドレスそのものは保存しない)
        t.string :mailbox_key, null: false
        t.bigint :uidvalidity
        t.bigint :last_uid, null: false, default: 0
        # 同時実行の防止(期限付き。EC2 停止などで解放されなくても期限後に次の実行が取れる)
        t.datetime :locked_until
        t.string :lock_token
        t.datetime :last_polled_at
        t.datetime :last_succeeded_at
        t.string :last_error_class
        # 直近の取り込み件数(例: "fetched=3 recorded=1 not_dsn=2")。アドレス・本文は入れない
        t.string :last_result
        t.timestamps
      end
    end
    unless index_exists?(:mail_delivery_inbox_cursors, :mailbox_key)
      add_index :mail_delivery_inbox_cursors, :mailbox_key, unique: true
    end
  end

  def down
    drop_table :mail_delivery_inbox_cursors if table_exists?(:mail_delivery_inbox_cursors)
    drop_table :mail_delivery_failures if table_exists?(:mail_delivery_failures)
    drop_table :mail_delivery_suppressions if table_exists?(:mail_delivery_suppressions)
    drop_table :mail_deliveries if table_exists?(:mail_deliveries)
  end
end
