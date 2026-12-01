require_relative "../../lib/migration_lock_wait_timeout"

class CreateProjectAnnouncements < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA のプロジェクト内の案内(スレッドへのリンク付きのお知らせ)と、その通知の紐づけ。
  # 案内先のスレッドが削除されたら案内は残して project_thread_id を NULL にする(画面では「削除された」とだけ出す)。
  # 通知は案内1件・宛先1人につき1件((project_announcement_id, visited_id) の一意制約)。
  # 途中で失敗しても再実行できるよう、有無を確認してから作る(MySQL の DDL は巻き戻らない)。
  def up
    unless table_exists?(:project_announcements)
      create_table :project_announcements do |t|
        t.bigint :project_id, null: false
        t.bigint :project_thread_id
        t.bigint :customer_id
        t.string :message, limit: 100
        t.timestamps
      end
    end
    add_index :project_announcements, [:project_id, :created_at] unless index_exists?(:project_announcements, [:project_id, :created_at])
    add_index :project_announcements, :project_thread_id unless index_exists?(:project_announcements, :project_thread_id)
    add_index :project_announcements, :customer_id unless index_exists?(:project_announcements, :customer_id)
    add_foreign_key :project_announcements, :projects, on_delete: :cascade unless foreign_key_exists?(:project_announcements, :projects)
    add_foreign_key :project_announcements, :project_threads, on_delete: :nullify unless foreign_key_exists?(:project_announcements, :project_threads)
    add_foreign_key :project_announcements, :customers, on_delete: :nullify unless foreign_key_exists?(:project_announcements, :customers)

    add_column :notifications, :project_announcement_id, :bigint unless column_exists?(:notifications, :project_announcement_id)
    unless index_exists?(:notifications, [:project_announcement_id, :visited_id])
      add_index :notifications, [:project_announcement_id, :visited_id], unique: true
    end
  end

  def down
    remove_index :notifications, [:project_announcement_id, :visited_id] if index_exists?(:notifications, [:project_announcement_id, :visited_id])
    remove_column :notifications, :project_announcement_id if column_exists?(:notifications, :project_announcement_id)
    drop_table :project_announcements if table_exists?(:project_announcements)
  end
end
