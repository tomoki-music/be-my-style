require_relative "../../lib/migration_lock_wait_timeout"

class CreateBusinessMediaUploads < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA の動画・音声の添付(ブラウザから S3 へ直接アップロードしたファイル)1件ごとの記録。
  # 誰がいつアップロードしたか(件数・容量の制限と、未送信・取消の片づけ)と、サーバー側の検証の結果を持つ。
  #   status: 0 pending(検証前) / 1 verified(検証済み・再生できる) / 2 rejected(検証で拒否・ファイル本体は削除済み)
  #   target_type / target_id: アップロードを受け付けた添付先(Community / ProjectThread / BusinessDirectConversation)。別の場所の投稿には使わせない
  #   claimed_at: 投稿への添付・取り消しのどちらかが確保した時刻(同じファイルを2つの投稿に付けたり、添付中に削除したりしない)
  #   verification_attempts: 検証を試みた回数(保存先の不調で何度も失敗するものを打ち切る)
  # 検証が済むまでは、投稿した本人を含めて再生・取得させない(Business::ChatAttachmentsController)。
  # ファイル(blob)の削除と一緒に消す(外部キーの cascade)。投稿者の会員データが完全削除されたときも消す。
  # 既存の表は変更しない。途中で失敗しても再実行できるよう、有無を確認してから作る(MySQL の DDL は巻き戻らない)。
  def up
    unless table_exists?(:business_media_uploads)
      create_table :business_media_uploads do |t|
        t.bigint :blob_id, null: false
        t.bigint :customer_id, null: false
        t.string :target_type, null: false, limit: 40
        t.bigint :target_id, null: false
        t.integer :kind, null: false
        t.integer :status, null: false, default: 0
        t.bigint :byte_size, null: false
        t.decimal :duration_seconds, precision: 8, scale: 2
        t.string :detected_format, limit: 20
        t.string :rejection_reason
        t.datetime :verified_at
        t.datetime :claimed_at
        t.integer :verification_attempts, null: false, default: 0
        t.timestamps
      end
    end
    add_index :business_media_uploads, :blob_id, unique: true unless index_exists?(:business_media_uploads, :blob_id)
    unless index_exists?(:business_media_uploads, [:customer_id, :created_at])
      add_index :business_media_uploads, [:customer_id, :created_at]
    end
    add_index :business_media_uploads, [:status, :created_at] unless index_exists?(:business_media_uploads, [:status, :created_at])
    unless foreign_key_exists?(:business_media_uploads, :active_storage_blobs)
      add_foreign_key :business_media_uploads, :active_storage_blobs, column: :blob_id, on_delete: :cascade
    end
    unless foreign_key_exists?(:business_media_uploads, :customers)
      add_foreign_key :business_media_uploads, :customers, on_delete: :cascade
    end
  end

  def down
    drop_table :business_media_uploads if table_exists?(:business_media_uploads)
  end
end
