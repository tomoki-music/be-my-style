require_relative "../../lib/migration_lock_wait_timeout"

class CreateBusinessDirectMessages < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA の個別メッセージ。運営者(システム管理者・コミュニティのオーナー・運営者)が管理対象の参加メンバーと始める。
  # 会話は2人の組につき1つ((customer_low_id, customer_high_id) の一意制約。小さい ID を low に入れる)。
  # 音楽側の DM(chat_rooms / chat_messages)とは別に持ち、互いの履歴は混ぜない。既存テーブルは変更しない。
  # 途中で失敗しても再実行できるよう、テーブル・索引・外部キーの有無を確認してから作る(MySQL の DDL は巻き戻らない)。
  def up
    unless table_exists?(:business_direct_conversations)
      create_table :business_direct_conversations do |t|
        t.bigint :customer_low_id, null: false
        t.bigint :customer_high_id, null: false
        t.bigint :started_by_id
        t.datetime :last_message_at
        t.datetime :customer_low_read_at
        t.datetime :customer_high_read_at
        t.timestamps
      end
    end
    unless index_exists?(:business_direct_conversations, [:customer_low_id, :customer_high_id])
      add_index :business_direct_conversations, [:customer_low_id, :customer_high_id], unique: true, name: "index_business_dm_conversations_on_pair"
    end
    unless index_exists?(:business_direct_conversations, :customer_high_id)
      add_index :business_direct_conversations, :customer_high_id
    end
    unless index_exists?(:business_direct_conversations, :started_by_id)
      add_index :business_direct_conversations, :started_by_id
    end

    unless table_exists?(:business_direct_messages)
      create_table :business_direct_messages do |t|
        t.bigint :business_direct_conversation_id, null: false
        t.bigint :customer_id, null: false
        t.text :body
        t.string :stamp_type
        t.integer :content_format, null: false, default: 2
        t.timestamps
      end
    end
    unless index_exists?(:business_direct_messages, [:business_direct_conversation_id, :created_at])
      add_index :business_direct_messages, [:business_direct_conversation_id, :created_at], name: "index_business_dm_messages_on_conversation_and_created_at"
    end
    add_index :business_direct_messages, :customer_id unless index_exists?(:business_direct_messages, :customer_id)

    unless foreign_key_exists?(:business_direct_conversations, :customers, column: :customer_low_id)
      add_foreign_key :business_direct_conversations, :customers, column: :customer_low_id, on_delete: :cascade
    end
    unless foreign_key_exists?(:business_direct_conversations, :customers, column: :customer_high_id)
      add_foreign_key :business_direct_conversations, :customers, column: :customer_high_id, on_delete: :cascade
    end
    unless foreign_key_exists?(:business_direct_conversations, :customers, column: :started_by_id)
      add_foreign_key :business_direct_conversations, :customers, column: :started_by_id, on_delete: :nullify
    end
    unless foreign_key_exists?(:business_direct_messages, :business_direct_conversations)
      add_foreign_key :business_direct_messages, :business_direct_conversations, on_delete: :cascade
    end
    unless foreign_key_exists?(:business_direct_messages, :customers)
      add_foreign_key :business_direct_messages, :customers, on_delete: :cascade
    end
  end

  def down
    drop_table :business_direct_messages if table_exists?(:business_direct_messages)
    drop_table :business_direct_conversations if table_exists?(:business_direct_conversations)
  end
end
