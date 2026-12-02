# コミュニティ・プロジェクトの「招待用URLをメンバーにも表示する」列(20261205100000)を、使い捨ての MySQL で検証する。
# 本番・開発の DB には使わない。指定したサーバーに専用の DB を1つ作り、終了時に削除する。
#
#   CHECK_MYSQL_HOST=127.0.0.1 CHECK_MYSQL_PORT=3307 CHECK_MYSQL_USER=root CONFIRM_DISPOSABLE=yes \
#     RAILS_ENV=test bundle exec rails runner script/business_member_share_link_mysql_check.rb
#
# 確認内容: 本番適用済みのスキーマ(BASE_COMMIT)+既存のコミュニティ・プロジェクトから適用 / 列の型・NULL 不可・既定値 1 /
# 既存の行は全列そのまま・表示する(1) / アプリのコードからも表示するとして読める / 表を作り直さない(INSTANT) /
# スキーマの変化は2つの表へのこの列の追加だけで、db/schema.rb にも同じ定義がある / 再実行・戻し・再適用・途中失敗後の再適用。
# 後の PR で別の列やマイグレーションが増えても結果が変わらないよう、比べるのはこの列と既存のデータだけにしている
# (db/schema.rb 全体とは比べない。後続のマイグレーションは適用しない)。
# MySQL 8.4 以外では止まる(ALLOW_NON_84=1 で手順そのものの確認用に実行できる)。
require "open3"
require "stringio"

module BusinessMemberShareLinkMysqlCheck
  # 本番に適用済みのスキーマ(schema version 20261204100000)を持つ main のコミット(PR #274 のマージ)。
  BASE_COMMIT = "a5179ef0".freeze
  BASE_VERSION = 20261204100000
  DB = "bms_member_share_link_check_tmp".freeze
  MIGRATIONS = Rails.root.join("db/migrate").to_s
  VERSION = "20261205100000".freeze
  TABLES = %w[communities projects].freeze
  LEGACY_IDS = [1, 2, 3].freeze
  COLUMN = "member_share_link_enabled".freeze
  EXPECTED_COLUMN = ["tinyint", "NO", "1"].freeze
  SCHEMA_LINE = 't.boolean "member_share_link_enabled", default: true, null: false'.freeze

  module_function

  def run
    guard!
    run_checks
  ensure
    cleanup!
  end

  def run_checks
    results = []
    check = lambda do |name, ok, detail = nil|
      results << ok
      puts "#{ok ? 'OK' : 'NG'}  #{name}#{detail ? "  (#{detail})" : ''}"
    end

    @created = true
    server.execute("CREATE DATABASE #{DB} CHARACTER SET utf8mb4")
    puts "MySQL #{connection.select_value('SELECT VERSION()')} / 起点 #{BASE_COMMIT} / 対象 #{VERSION}"

    fresh_db!
    before = legacy_rows
    versions_before = row_versions
    schema_before = dump_schema
    check.call("起点: 本番と同じスキーマに #{COLUMN} 列は無く、対象のマイグレーションだけが未適用",
               TABLES.none? { |t| connection.column_exists?(t, COLUMN) } && pending_versions == [VERSION], pending_versions.inspect)

    migrate_up
    schema_after = dump_schema
    check.call("適用: 成功し、未適用のマイグレーションが残らない", pending_versions.empty?)
    check.call("適用: communities・projects とも tinyint(boolean)・NULL 不可・既定値 1", columns_ok?, columns.inspect)
    check.call("適用: 表を作り直していない(INSTANT で各表の行バージョンが1つ増える)",
               row_versions == versions_before.transform_values { |v| v + 1 }, "TOTAL_ROW_VERSIONS #{versions_before} → #{row_versions}")
    after = legacy_rows
    check.call("既存の行: 件数・ID・名前・日時はそのまま",
               TABLES.all? { |t| after[t].map { |row| row.first(before[t].first.size) } == before[t] }, after.inspect)
    check.call("既存の行: すべて表示する(1)", TABLES.all? { |t| after[t].all? { |row| row.last.to_i == 1 } })

    Community.reset_column_information
    Project.reset_column_information
    check.call("アプリ: 既存のコミュニティ・プロジェクトは表示する(true)として読める",
               Community.where(id: LEGACY_IDS).pluck(COLUMN) == [true] * 3 && Project.where(id: LEGACY_IDS).pluck(COLUMN) == [true] * 3)
    app_checks(check)

    check.call("スキーマ: 変化は communities・projects への #{COLUMN} 列の追加だけ", only_column_added?(schema_before, schema_after))
    schema_rb = File.read(Rails.root.join("db/schema.rb"))
    check.call("スキーマ: db/schema.rb の communities・projects にも同じ定義がある(後から増えた列は比べない)",
               TABLES.all? { |t| column_lines(table_block(schema_rb, t)) == [SCHEMA_LINE] })

    migrate_up
    check.call("再実行: もう一度 migrate しても何も起きない", pending_versions.empty? && columns_ok?)

    ActiveRecord::Migration.suppress_messages { context.down(BASE_VERSION) }
    check.call("戻し: down で列だけ消え、既存の行は残る",
               TABLES.none? { |t| connection.column_exists?(t, COLUMN) } && legacy_rows == before && pending_versions == [VERSION])

    migrate_up
    check.call("再適用: 戻したあともう一度適用でき、既存の行は表示する(1)",
               pending_versions.empty? && columns_ok? && TABLES.all? { |t| legacy_rows[t].all? { |row| row.last.to_i == 1 } })

    # MySQL の DDL は巻き戻らないため、communities だけ列が追加され記録が無い状態(projects で失敗)を作ってから再実行する。
    ActiveRecord::Migration.suppress_messages { context.down(BASE_VERSION) }
    connection.add_column(:communities, COLUMN, :boolean, default: true, null: false)
    migrate_up
    check.call("途中失敗後: communities だけ列が先に追加され記録が無い状態からでも再実行できる", pending_versions.empty? && columns_ok?)

    puts(results.all? ? "結果: すべて OK" : "結果: NG あり")
    results.all?
  end

  def app_checks(check)
    community = Community.find(1)
    project = Project.find(1)
    stored = [false, true].map do |value|
      # 検証用の行は紹介文などを持たないため、バリデーションを通さずこの列だけをアプリ経由で書く。
      community.update_columns(COLUMN => value)
      project.update_columns(COLUMN => value)
      TABLES.all? { |t| connection.select_value("SELECT #{COLUMN} FROM #{t} WHERE id = 1").to_i == (value ? 1 : 0) } &&
        community.reload.member_share_link_enabled == value && project.reload.member_share_link_enabled == value
    end
    check.call("アプリ: 表示しない=0・表示する=1 で保存・再読込できる", stored.all?)

    created = Project.create!(community_id: 1, customer_id: 1, title: "新規")
    check.call("アプリ: 新しいプロジェクトの既定は表示する", created.reload.member_share_link_enabled == true)
    # 後の PR で増えた関連を destroy が参照しないよう、作った行(と作成時に自動で作られる全体トーク)だけを SQL で消す。
    connection.execute("DELETE FROM project_threads WHERE project_id = #{created.id}")
    connection.execute("DELETE FROM projects WHERE id = #{created.id}")
    # 保存で更新日時が変わるため、戻しの確認(既存の行がそのまま残るか)に備えて元の値に戻す。
    TABLES.each { |t| connection.execute("UPDATE #{t} SET updated_at = created_at WHERE id = 1") }
  end

  def guard!
    abort "CONFIRM_DISPOSABLE=yes を指定してください(使い捨ての MySQL にだけ使う)" unless ENV["CONFIRM_DISPOSABLE"] == "yes"
    abort "production 環境では実行しない" if Rails.env.production?
    host = ENV["CHECK_MYSQL_HOST"].to_s
    abort "CHECK_MYSQL_HOST を指定してください" if host.empty?
    abort "RDS のエンドポイントには実行しない" if host.include?("rds.amazonaws.com")
    abort "アプリの DB_HOST と同じホストには実行しない" if host == ENV["DB_HOST"].to_s
    existing = server.select_values("SHOW DATABASES").map(&:to_s) & [DB]
    abort "#{existing.join(', ')} が既にあります。前回の残りなら中身を確認してから削除してください" if existing.any?
    version = server.select_value("SELECT VERSION()").to_s
    abort "MySQL #{version} です(8.4 で検証する。手順の確認だけなら ALLOW_NON_84=1)" unless version.start_with?("8.4.") || ENV["ALLOW_NON_84"] == "1"
  end

  def connection_config(database = nil)
    {
      adapter: "mysql2", encoding: "utf8mb4", collation: "utf8mb4_general_ci",
      host: ENV["CHECK_MYSQL_HOST"], port: ENV.fetch("CHECK_MYSQL_PORT", 3306).to_i,
      username: ENV.fetch("CHECK_MYSQL_USER", "root"), password: ENV["CHECK_MYSQL_PASSWORD"],
      database: database, pool: 2
    }.compact
  end

  def server
    @server ||= begin
      ActiveRecord::Base.establish_connection(connection_config)
      ActiveRecord::Base.connection
    end
  end

  def connection
    ActiveRecord::Base.connection
  end

  def use_database(name)
    @server = nil
    ActiveRecord::Base.establish_connection(connection_config(name))
  end

  def context
    ActiveRecord::MigrationContext.new(MIGRATIONS, ActiveRecord::SchemaMigration)
  end

  def migrate_up
    ActiveRecord::Migration.suppress_messages { context.up(VERSION.to_i) }
  end

  # 対象より後に追加されたマイグレーションは、この検証の対象外にする(後の PR で増えても判定が変わらないように)。
  def pending_versions
    targets = context.migrations.select { |m| m.version <= VERSION.to_i }.map { |m| m.version.to_s }
    targets - connection.select_values("SELECT version FROM schema_migrations").map(&:to_s)
  end

  def base_schema
    out, status = Open3.capture2("git", "-C", Rails.root.to_s, "show", "#{BASE_COMMIT}:db/schema.rb")
    abort "git show #{BASE_COMMIT}:db/schema.rb に失敗しました" unless status.success?
    out
  end

  # 本番と同じ main 時点のスキーマに、既存のコミュニティ・プロジェクト(この列が無い時代の行)を入れる。
  def fresh_db!
    use_database(DB)
    ActiveRecord::Migration.suppress_messages { eval(base_schema, TOPLEVEL_BINDING) }
    ActiveRecord::SchemaMigration.create_table
    context.migrations.each do |m|
      next if m.version >= VERSION.to_i

      connection.execute("INSERT IGNORE INTO schema_migrations (version) VALUES ('#{m.version}')")
    end
    c = connection
    now = "'2026-01-01 00:00:00'"
    c.execute("SET FOREIGN_KEY_CHECKS=0")
    c.execute("INSERT INTO domains (id, name, created_at, updated_at) VALUES (1, 'business', #{now}, #{now})")
    c.execute("INSERT INTO customers (id, email, joined_on, created_at, updated_at) VALUES (1, 'u1@example.com', '2026-01-01', #{now}, #{now})")
    LEGACY_IDS.each do |id|
      at = "'2026-11-0#{id} 10:00:00'"
      c.execute("INSERT INTO communities (id, domain_id, owner_id, name, join_approval_mode, created_at, updated_at) VALUES (#{id}, 1, 1, 'c#{id}', #{id % 2}, #{at}, #{at})")
      c.execute("INSERT INTO projects (id, community_id, customer_id, title, description, status, join_approval_mode, visibility, created_at, updated_at) VALUES (#{id}, 1, 1, 'p#{id}', 'd#{id}', #{id - 1}, #{id % 2}, #{id % 2}, #{at}, #{at})")
    end
    c.execute("SET FOREIGN_KEY_CHECKS=1")
  end

  def legacy_rows
    base = {
      "communities" => "id, domain_id, owner_id, name, join_approval_mode",
      "projects" => "id, community_id, customer_id, title, description, status, join_approval_mode, visibility"
    }
    TABLES.to_h do |t|
      cols = "#{base[t]}, DATE_FORMAT(created_at, '%Y-%m-%d %H:%i:%s'), DATE_FORMAT(updated_at, '%Y-%m-%d %H:%i:%s')"
      cols += ", #{COLUMN}" if connection.column_exists?(t, COLUMN)
      [t, connection.select_rows("SELECT #{cols} FROM #{t} WHERE id IN (#{LEGACY_IDS.join(', ')}) ORDER BY id")]
    end
  end

  def columns
    TABLES.to_h do |t|
      [t, connection.select_rows(<<~SQL).first]
        SELECT DATA_TYPE, IS_NULLABLE, COLUMN_DEFAULT FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{t}' AND COLUMN_NAME = '#{COLUMN}'
      SQL
    end
  end

  def columns_ok?
    columns.values.all? { |c| c == EXPECTED_COLUMN }
  end

  def row_versions
    TABLES.to_h do |t|
      [t, connection.select_value("SELECT TOTAL_ROW_VERSIONS FROM information_schema.INNODB_TABLES WHERE NAME = CONCAT(DATABASE(), '/#{t}')").to_i]
    end
  end

  # 適用前と比べて、communities・projects にこの列の1行ずつが加わった以外は何も変わっていないこと。
  def only_column_added?(before, after)
    TABLES.all? { |t| column_lines(table_block(after, t)) == [SCHEMA_LINE] } && column_lines(after).size == TABLES.size &&
      after.lines.reject { |line| line.strip == SCHEMA_LINE }.join == before
  end

  def table_block(schema, table)
    schema[/^  create_table "#{table}".*?^  end$/m].to_s
  end

  def column_lines(text)
    text.lines.map(&:strip).select { |line| line.include?("\"#{COLUMN}\"") }
  end

  def dump_schema
    io = StringIO.new
    ActiveRecord::SchemaDumper.dump(connection, io)
    io.string.sub(/version: [\d_]+/, "")
  end

  def cleanup!
    # guard! で止まった場合(既存の同名 DB がある等)は何も消さない。
    return unless @created

    use_database(nil)
    connection.execute("DROP DATABASE IF EXISTS #{DB}")
  rescue StandardError => e
    warn "後片付けに失敗しました(#{e.class})。#{DB} を手動で削除してください"
  end
end

ActiveRecord::Base.logger = nil
exit(BusinessMemberShareLinkMysqlCheck.run ? 0 : 1)
