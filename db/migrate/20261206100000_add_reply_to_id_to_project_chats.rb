require_relative "../../lib/migration_lock_wait_timeout"

class AddReplyToIdToProjectChats < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA のスレッドで、特定のメッセージへの返信を記録する(返信先の投稿の ID)。既存の投稿は NULL(返信ではない)。
  #
  # 返信先が削除されても返信は残し、画面では「元のメッセージは削除されました」と出す(削除済みの本文は引用として残さない)。
  # そのため外部キーは付けない(外部キーがあると返信先を消せない/消すと NULL になり、削除されたことが分からなくなる)。
  # 返信先からその返信を引くことはないので索引も付けない。
  #
  # MySQL では表を書き換えない ALGORITHM=INSTANT を明示し、使えない場合は表をコピーせずに失敗させる。
  # 開始時と終了時の短い排他メタデータロックの待ちは MigrationLockWaitTimeout で 5 秒に制限する。
  # 途中で失敗しても再実行できるよう、列の有無を確認してから追加する。
  def up
    return if column_exists?(:project_chats, :reply_to_id)
    return add_column(:project_chats, :reply_to_id, :bigint) unless mysql?

    execute "ALTER TABLE project_chats ADD COLUMN reply_to_id bigint NULL, ALGORITHM=INSTANT"
  end

  def down
    remove_column :project_chats, :reply_to_id if column_exists?(:project_chats, :reply_to_id)
  end

  private

  def mysql?
    connection.adapter_name.match?(/mysql/i)
  end
end
