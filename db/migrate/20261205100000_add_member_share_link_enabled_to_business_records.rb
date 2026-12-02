require_relative "../../lib/migration_lock_wait_timeout"

class AddMemberShareLinkEnabledToBusinessRecords < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA のコミュニティ・プロジェクトの詳細画面にある「招待用URL」を、一般メンバーにも表示するか。
  # 既定は表示(true)で、既存の行も今の見え方のまま。OFF ではシステム管理者と(親)コミュニティのオーナー本人だけに表示する。
  # 途中で失敗しても再実行できるよう、有無を確認してから足す。
  TABLES = %i[communities projects].freeze

  def up
    TABLES.each do |table|
      next if column_exists?(table, :member_share_link_enabled)

      add_column table, :member_share_link_enabled, :boolean, null: false, default: true
    end
  end

  def down
    TABLES.each do |table|
      remove_column table, :member_share_link_enabled if column_exists?(table, :member_share_link_enabled)
    end
  end
end
