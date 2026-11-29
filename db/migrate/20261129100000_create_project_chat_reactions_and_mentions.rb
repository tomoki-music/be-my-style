require_relative "../../lib/migration_lock_wait_timeout"

class CreateProjectChatReactionsAndMentions < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA のスレッド投稿へのリアクション(1人1投稿1種類)と、投稿内のメンション(宛先の会員)。
  # 既存テーブルは変更せず、新しいテーブルだけを作る。投稿・会員の削除と一緒に消えるよう外部キーは cascade にする。
  # 途中で失敗しても再実行できるよう、テーブル・索引・外部キーの有無を確認してから作る(MySQL の DDL は巻き戻らない)。
  def up
    unless table_exists?(:project_chat_reactions)
      create_table :project_chat_reactions do |t|
        t.bigint :project_chat_id, null: false
        t.bigint :customer_id, null: false
        t.string :reaction_type, null: false
        t.timestamps
      end
    end
    unless index_exists?(:project_chat_reactions, [:project_chat_id, :customer_id])
      add_index :project_chat_reactions, [:project_chat_id, :customer_id], unique: true
    end
    add_index :project_chat_reactions, :customer_id unless index_exists?(:project_chat_reactions, :customer_id)

    unless table_exists?(:project_chat_mentions)
      create_table :project_chat_mentions do |t|
        t.bigint :project_chat_id, null: false
        t.bigint :customer_id, null: false
        t.timestamps
      end
    end
    unless index_exists?(:project_chat_mentions, [:project_chat_id, :customer_id])
      add_index :project_chat_mentions, [:project_chat_id, :customer_id], unique: true
    end
    add_index :project_chat_mentions, :customer_id unless index_exists?(:project_chat_mentions, :customer_id)

    %i[project_chat_reactions project_chat_mentions].each do |table|
      add_foreign_key table, :project_chats, on_delete: :cascade unless foreign_key_exists?(table, :project_chats)
      add_foreign_key table, :customers, on_delete: :cascade unless foreign_key_exists?(table, :customers)
    end
  end

  def down
    drop_table :project_chat_mentions if table_exists?(:project_chat_mentions)
    drop_table :project_chat_reactions if table_exists?(:project_chat_reactions)
  end
end
