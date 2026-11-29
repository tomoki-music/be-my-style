require_relative "../../lib/migration_lock_wait_timeout"

# 確認用(マージしない): require_relative を書かずに MigrationLockWaitTimeout を参照する。
class VerifyMigrationLoadCheck < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  def up; end

  def down; end
end
