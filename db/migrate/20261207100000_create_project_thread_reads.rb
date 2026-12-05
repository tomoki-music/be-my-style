require_relative "../../lib/migration_lock_wait_timeout"

class CreateProjectThreadReads < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA のスレッドで、会員ごとに「どの投稿まで読んだか」を記録する(通知ベルの既読 notifications.checked とは別)。
  #   last_read_chat_id: 読み終えた投稿の ID。これより後の、自分以外の投稿が未読。画面に表示された範囲に応じて進め、戻さない。
  # 1会員1スレッドにつき1行(一意索引)。投稿が削除されても記録は残す(ID の大小で比べるだけなので、外部キー・索引は付けない)。
  # スレッドが削除されたとき・会員の行が完全に削除されたときは一緒に消す(外部キーの cascade)。
  # 新しい表を作るだけで既存の表は変更しない。途中で失敗しても再実行できるよう、有無を確認してから作る(MySQL の DDL は巻き戻らない)。
  def up
    unless table_exists?(:project_thread_reads)
      create_table :project_thread_reads do |t|
        t.bigint :customer_id, null: false
        t.bigint :project_thread_id, null: false
        t.bigint :last_read_chat_id, null: false
        t.timestamps
      end
    end
    unless index_exists?(:project_thread_reads, [:customer_id, :project_thread_id])
      add_index :project_thread_reads, [:customer_id, :project_thread_id], unique: true
    end
    add_index :project_thread_reads, :project_thread_id unless index_exists?(:project_thread_reads, :project_thread_id)
    unless foreign_key_exists?(:project_thread_reads, :customers)
      add_foreign_key :project_thread_reads, :customers, on_delete: :cascade
    end
    unless foreign_key_exists?(:project_thread_reads, :project_threads)
      add_foreign_key :project_thread_reads, :project_threads, on_delete: :cascade
    end
  end

  def down
    drop_table :project_thread_reads if table_exists?(:project_thread_reads)
  end
end
