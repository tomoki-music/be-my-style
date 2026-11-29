require "rails_helper"
require "open3"
require "tmpdir"

# script/check_migration_loadable.rb(Required checks の Migration load check)が、読み込み・構文・クラス名の
# 問題を検出し、正しいマイグレーションは通すこと。各ケースは本番と同じく別プロセスの rails runner で確かめる。
RSpec.describe "script/check_migration_loadable.rb" do
  def run_check(file_name, source)
    Dir.mktmpdir do |dir|
      migrate_dir = File.join(dir, "db", "migrate")
      FileUtils.mkdir_p(migrate_dir)
      path = File.join(migrate_dir, file_name)
      File.write(path, source)
      Open3.capture2e(
        { "RAILS_ENV" => "test", "DISABLE_SPRING" => "1" },
        "bundle", "exec", "rails", "runner", Rails.root.join("script/check_migration_loadable.rb").to_s, path,
        chdir: Rails.root.to_s
      )
    end
  end

  it "require_relative で部品を読み込む正しいマイグレーションは通る" do
    output, status = run_check("20990101000000_create_load_check_examples.rb", <<~RUBY)
      require_relative "#{Rails.root.join('lib/migration_lock_wait_timeout')}"

      class CreateLoadCheckExamples < ActiveRecord::Migration[6.1]
        include MigrationLockWaitTimeout

        def up
          create_table :load_check_examples
        end
      end
    RUBY
    expect(status).to be_success, output
    expect(output).to include("OK", "CreateLoadCheckExamples")
    expect(ActiveRecord::Base.connection.table_exists?(:load_check_examples)).to be false
  end

  it "require_relative を書き忘れて部品の定数を参照すると失敗する(2026-11-29 の本番デプロイ失敗と同じ形)" do
    output, status = run_check("20990101000001_create_missing_requires.rb", <<~RUBY)
      class CreateMissingRequires < ActiveRecord::Migration[6.1]
        include MigrationLockWaitTimeout
      end
    RUBY
    expect(status).not_to be_success
    expect(output).to include("NG", "NameError", "MigrationLockWaitTimeout")
  end

  it "構文エラーは失敗する" do
    output, status = run_check("20990101000002_broken_syntax.rb", "class BrokenSyntax < ActiveRecord::Migration[6.1]\n  def up\nend\n")
    expect(status).not_to be_success
    expect(output).to include("NG", "SyntaxError")
  end

  it "ファイル名とクラス名が合わない・マイグレーションでないクラスは失敗する" do
    output, status = run_check("20990101000003_expected_name.rb", "class OtherName < ActiveRecord::Migration[6.1]; end\n")
    expect(status).not_to be_success
    expect(output).to include("NG", "ExpectedName が定義されていません")

    output, status = run_check("20990101000004_not_a_migration.rb", "class NotAMigration; end\n")
    expect(status).not_to be_success
    expect(output).to include("NG", "ActiveRecord::Migration のサブクラスではありません")
  end

  it "読み込むだけで SQL を実行するファイルは失敗する(確認で DB を変更しない)" do
    output, status = run_check("20990101000005_runs_sql_on_load.rb", <<~RUBY)
      ActiveRecord::Base.connection.execute("SELECT 1")
      class RunsSqlOnLoad < ActiveRecord::Migration[6.1]; end
    RUBY
    expect(status).not_to be_success
    expect(output).to include("NG", "読み込み中に SQL が実行されました")
  end

  it "ファイル名の形式が違うものは失敗する" do
    output, status = run_check("create_without_version.rb", "class CreateWithoutVersion < ActiveRecord::Migration[6.1]; end\n")
    expect(status).not_to be_success
    expect(output).to include("NG", "ファイル名")
  end
end
