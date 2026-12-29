require_relative "../../lib/migration_lock_wait_timeout"

class CreateMusicPushSubscriptions < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # BeMyStyle の Web Push の購読(端末・ブラウザごと)。1つの端末(endpoint)は1人の会員だけに紐づける
  # (同じ端末で別のアカウントが購読し直したら付け替える)。endpoint は長い URL のため、一意制約は SHA-256 の値に付ける。
  # 既存テーブルは変更しない。途中で失敗しても再実行できるよう、有無を確認してから作る(MySQL の DDL は巻き戻らない)。
  def up
    unless table_exists?(:music_push_subscriptions)
      create_table :music_push_subscriptions do |t|
        t.bigint :customer_id, null: false
        t.text :endpoint, null: false
        t.string :endpoint_digest, limit: 64, null: false
        t.string :p256dh, null: false
        t.string :auth, null: false
        t.boolean :badge_enabled, null: false, default: true
        t.string :user_agent
        t.datetime :last_delivered_at
        t.timestamps
      end
    end
    unless index_exists?(:music_push_subscriptions, :endpoint_digest)
      add_index :music_push_subscriptions, :endpoint_digest, unique: true
    end
    add_index :music_push_subscriptions, :customer_id unless index_exists?(:music_push_subscriptions, :customer_id)
    unless foreign_key_exists?(:music_push_subscriptions, :customers)
      add_foreign_key :music_push_subscriptions, :customers, on_delete: :cascade
    end
  end

  def down
    drop_table :music_push_subscriptions if table_exists?(:music_push_subscriptions)
  end
end
