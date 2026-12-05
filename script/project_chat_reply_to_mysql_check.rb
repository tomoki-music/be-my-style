# スレッド投稿の返信先の列 project_chats.reply_to_id(20261206100000)を、使い捨ての MySQL で検証する。
# 本番・開発の DB には使わない。指定したサーバーに専用の DB を1つ作り、終了時に削除する。
#
#   CHECK_MYSQL_HOST=127.0.0.1 CHECK_MYSQL_PORT=3307 CHECK_MYSQL_USER=root CONFIRM_DISPOSABLE=yes \
#     RAILS_ENV=test bundle exec rails runner script/project_chat_reply_to_mysql_check.rb
#
# 確認内容: 本番適用済みのスキーマ(BASE_COMMIT)+既存の投稿から適用 / 列の型・NULL 可・既定値なし・外部キーと索引なし /
# 既存の投稿は全列そのまま・返信ではない(NULL) / アプリから返信を保存・読み込みでき、返信先を消しても返信は残る /
# 表を作り直さない(INSTANT) / スキーマの変化はこの列の追加だけで、db/schema.rb にも同じ定義がある /
# 再実行・戻し・再適用・列だけ先にある状態からの再適用。
# 後の PR で別の列やマイグレーションが増えても結果が変わらないよう、比べるのはこの列と既存のデータだけにしている
# (db/schema.rb 全体とは比べない。後続のマイグレーションは適用しない)。
# MySQL 8.4 以外では止まる(ALLOW_NON_84=1 で手順そのものの確認用に実行できる)。
require "open3"
require "stringio"

module ProjectChatReplyToMysqlCheck
  # 本番に適用済みのスキーマ(schema version 20261205100000)を持つ main のコミット(PR #282 のマージ)。
  BASE_COMMIT = "a1ad4bbb".freeze
  BASE_VERSION = 20261205100000
  DB = "bms_project_chat_reply_to_check_tmp".freeze
  MIGRATIONS = Rails.root.join("db/migrate").to_s
  VERSION = "20261206100000".freeze
  TABLE = "project_chats".freeze
  COLUMN = "reply_to_id".freeze
  LEGACY_IDS = [1, 2, 3].freeze
  EXPECTED_COLUMN = ["bigint", "YES", nil].freeze
  SCHEMA_LINE = 't.bigint "reply_to_id"'.freeze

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
    version_before = row_version
    schema_before = dump_schema
    check.call("起点: 本番と同じスキーマに #{COLUMN} 列は無く、対象のマイグレーションだけが未適用",
               !connection.column_exists?(TABLE, COLUMN) && pending_versions == [VERSION], pending_versions.inspect)

    migrate_up
    schema_after = dump_schema
    check.call("適用: 成功し、未適用のマイグレーションが残らない", pending_versions.empty?)
    check.call("適用: bigint・NULL 可・既定値なし", column == EXPECTED_COLUMN, column.inspect)
    check.call("適用: 外部キー・索引は付けない(返信先を消しても返信を残すため)", foreign_keys.empty? && indexes_on_column.empty?,
               "fk=#{foreign_keys.inspect} index=#{indexes_on_column.inspect}")
    check.call("適用: 表を作り直していない(INSTANT で行バージョンが1つ増える)", row_version == version_before + 1,
               "TOTAL_ROW_VERSIONS #{version_before} → #{row_version}")
    after = legacy_rows
    check.call("既存の投稿: 件数・ID・本文・日時はそのまま", after.map { |row| row.first(before.first.size) } == before, after.inspect)
    check.call("既存の投稿: すべて返信ではない(NULL)", after.all? { |row| row.last.nil? })

    ProjectChat.reset_column_information
    check.call("アプリ: 既存の投稿は返信ではないとして読める", ProjectChat.where(id: LEGACY_IDS).map(&:reply?) == [false] * 3)
    app_checks(check)

    check.call("スキーマ: 変化は project_chats への #{COLUMN} 列の追加だけ", only_column_added?(schema_before, schema_after))
    schema_rb = File.read(Rails.root.join("db/schema.rb"))
    check.call("スキーマ: db/schema.rb の project_chats にも同じ定義がある(後から増えた列は比べない)",
               column_lines(table_block(schema_rb, TABLE)) == [SCHEMA_LINE])

    migrate_up
    check.call("再実行: もう一度 migrate しても何も起きない", pending_versions.empty? && column == EXPECTED_COLUMN)

    ActiveRecord::Migration.suppress_messages { context.run(:down, VERSION.to_i) }
    check.call("戻し: down で列だけ消え、既存の投稿は残る",
               !connection.column_exists?(TABLE, COLUMN) && legacy_rows == before && pending_versions == [VERSION])

    migrate_up
    check.call("再適用: 戻したあともう一度適用でき、既存の投稿は返信ではない(NULL)",
               pending_versions.empty? && column == EXPECTED_COLUMN && legacy_rows.all? { |row| row.last.nil? })

    # MySQL の DDL は巻き戻らないため、列だけ追加され記録が無い状態(終了直前の失敗)を作ってから再実行する。
    ActiveRecord::Migration.suppress_messages { context.run(:down, VERSION.to_i) }
    connection.add_column(TABLE, COLUMN, :bigint)
    migrate_up
    check.call("途中失敗後: 列が先に追加され記録が無い状態からでも再実行できる", pending_versions.empty? && column == EXPECTED_COLUMN)

    puts(results.all? ? "結果: すべて OK" : "結果: NG あり")
    results.all?
  end

  def app_checks(check)
    original = ProjectChat.find(1)
    reply = ProjectChat.create!(project_id: 1, project_thread_id: 1, customer_id: 1, body: "返信", reply_to: original)
    check.call("アプリ: 同じスレッドの投稿への返信を保存・再読込できる",
               connection.select_value("SELECT #{COLUMN} FROM #{TABLE} WHERE id = #{reply.id}").to_i == 1 && reply.reload.reply_to == original)

    other = ProjectChat.new(project_id: 1, project_thread_id: 1, customer_id: 1, body: "不正", reply_to_id: 3)
    check.call("アプリ: 別スレッドの投稿は返信先にできない", !other.valid?)

    # 返信先を消しても返信は残り、削除されたことが分かる(外部キーが無いので値は残る)。
    deleted = ProjectChat.create!(project_id: 1, project_thread_id: 1, customer_id: 1, body: "消す投稿")
    survivor = ProjectChat.create!(project_id: 1, project_thread_id: 1, customer_id: 1, body: "残る返信", reply_to: deleted)
    deleted.destroy!
    check.call("アプリ: 返信先を削除しても返信は残り、返信先は削除済みとして読める",
               survivor.reload.reply_to_id == deleted.id && survivor.reply_to_deleted?)

    # 戻しの確認(既存の投稿がそのまま残るか)に備えて、作った投稿だけを SQL で消す。
    connection.execute("DELETE FROM #{TABLE} WHERE id NOT IN (#{LEGACY_IDS.join(', ')})")
    connection.execute("UPDATE project_threads SET last_posted_at = '2026-11-01 10:00:00'")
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

  # 本番と同じ main 時点のスキーマに、既存の投稿(この列が無い時代の行)を入れる。投稿 3 だけ別スレッド。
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
    c.execute("INSERT INTO communities (id, domain_id, owner_id, name, created_at, updated_at) VALUES (1, 1, 1, 'c1', #{now}, #{now})")
    c.execute("INSERT INTO projects (id, community_id, customer_id, title, description, created_at, updated_at) VALUES (1, 1, 1, 'p1', 'd1', #{now}, #{now})")
    [[1, "全体トーク", 1], [2, "日程調整", "NULL"]].each do |id, title, general|
      c.execute("INSERT INTO project_threads (id, project_id, customer_id, title, general, last_posted_at, created_at, updated_at) " \
                "VALUES (#{id}, 1, 1, '#{title}', #{general}, '2026-11-01 10:00:00', #{now}, #{now})")
    end
    LEGACY_IDS.each do |id|
      at = "'2026-11-0#{id} 10:00:00'"
      c.execute("INSERT INTO project_chats (id, project_id, customer_id, body, content_format, project_thread_id, created_at, updated_at) " \
                "VALUES (#{id}, 1, 1, 'b#{id}', #{id % 2}, #{id == 3 ? 2 : 1}, #{at}, #{at})")
    end
    c.execute("SET FOREIGN_KEY_CHECKS=1")
  end

  def legacy_rows
    cols = "id, project_id, customer_id, body, content_format, project_thread_id, " \
           "DATE_FORMAT(created_at, '%Y-%m-%d %H:%i:%s'), DATE_FORMAT(updated_at, '%Y-%m-%d %H:%i:%s')"
    cols += ", #{COLUMN}" if connection.column_exists?(TABLE, COLUMN)
    connection.select_rows("SELECT #{cols} FROM #{TABLE} WHERE id IN (#{LEGACY_IDS.join(', ')}) ORDER BY id")
  end

  def column
    connection.select_rows(<<~SQL).first
      SELECT DATA_TYPE, IS_NULLABLE, COLUMN_DEFAULT FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}' AND COLUMN_NAME = '#{COLUMN}'
    SQL
  end

  def foreign_keys
    connection.select_values(<<~SQL)
      SELECT CONSTRAINT_NAME FROM information_schema.KEY_COLUMN_USAGE
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}' AND COLUMN_NAME = '#{COLUMN}' AND REFERENCED_TABLE_NAME IS NOT NULL
    SQL
  end

  def indexes_on_column
    connection.select_values(<<~SQL)
      SELECT INDEX_NAME FROM information_schema.STATISTICS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}' AND COLUMN_NAME = '#{COLUMN}'
    SQL
  end

  def row_version
    connection.select_value("SELECT TOTAL_ROW_VERSIONS FROM information_schema.INNODB_TABLES WHERE NAME = CONCAT(DATABASE(), '/#{TABLE}')").to_i
  end

  # 適用前と比べて、project_chats にこの列の1行が加わった以外は何も変わっていないこと。
  def only_column_added?(before, after)
    column_lines(table_block(after, TABLE)) == [SCHEMA_LINE] && column_lines(after).size == 1 &&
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
exit(ProjectChatReplyToMysqlCheck.run ? 0 : 1)
