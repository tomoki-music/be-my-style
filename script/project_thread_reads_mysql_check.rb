# スレッドの既読位置の表 project_thread_reads(20261207100000)を、使い捨ての MySQL で実際に適用して検証する。
# 本番・開発の DB には使わない。指定したサーバーに専用の DB を1つ作り、終了時に削除する。
#
#   CHECK_MYSQL_HOST=127.0.0.1 CHECK_MYSQL_PORT=3306 CHECK_MYSQL_USER=root CONFIRM_DISPOSABLE=yes \
#     RAILS_ENV=test bundle exec rails runner script/project_thread_reads_mysql_check.rb
#
# 確認内容: 本番適用済みのスキーマ(BASE_COMMIT)+既存のスレッド・投稿から適用 / 列の型・NULL 可否・一意索引・索引・
# 外部キー(スレッド・会員の削除で消える) / 既存のスレッド・投稿はそのまま / アプリから既読位置を作って進め、戻さない /
# 同時に進めても1行で、一番進んだ位置になる / db/schema.rb にも同じ定義がある / 再実行・戻し・途中失敗後の再適用。
# 後の PR でマイグレーションが増えても結果が変わらないよう、比べるのはこの変更の対象だけにしている。
# MySQL 8.4 以外では止まる(ALLOW_NON_84=1 で手順そのものの確認用に実行できる)。
require "open3"
require "stringio"

module ProjectThreadReadsMysqlCheck
  # 本番に適用済みのスキーマ(schema version 20261206100000)を持つ main のコミット(PR #285 のマージ)。
  BASE_COMMIT = "014ad688".freeze
  BASE_VERSION = 20261206100000
  DB = "bms_project_thread_reads_check_tmp".freeze
  MIGRATIONS = Rails.root.join("db/migrate").to_s
  VERSION = "20261207100000".freeze
  TABLE = "project_thread_reads".freeze
  EXPECTED_FKS = [%w[project_thread_reads customer_id customers CASCADE], %w[project_thread_reads project_thread_id project_threads CASCADE]].freeze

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
    before = existing_rows
    check.call("起点: 既読位置の表は無く、対象のマイグレーションだけが未適用",
               !connection.table_exists?(TABLE) && pending_versions == [VERSION], pending_versions.inspect)

    migrate_up
    check.call("適用: 成功し、未適用のマイグレーションが残らない", pending_versions.empty?)
    structure_checks(check)
    check.call("既存のデータ: 会員・スレッド・投稿の行はそのまま", existing_rows == before, before.map(&:size).inspect)
    check.call("既存のデータ: 既読位置の行は作らない(記録の無い人には未読を出さない)", connection.select_value("SELECT COUNT(*) FROM #{TABLE}").to_i.zero?)

    app_checks(check)

    schema_rb = File.read(Rails.root.join("db/schema.rb"))
    dumped = dump_schema
    check.call("スキーマ: db/schema.rb の #{TABLE} が実際の表と同じ", table_block(schema_rb, TABLE) == table_block(dumped, TABLE) && table_block(dumped, TABLE).present?)
    expected_fks = foreign_key_lines(dumped)
    check.call("スキーマ: db/schema.rb の外部キーが実際の表と同じ", expected_fks.size == 2 && (expected_fks - foreign_key_lines(schema_rb)).empty?, expected_fks.inspect)

    migrate_up
    check.call("再実行: もう一度 migrate しても何も起きない", pending_versions.empty? && structure_ok?)

    ActiveRecord::Migration.suppress_messages { context.down(BASE_VERSION) }
    check.call("戻し: down で表だけ消え、既存のデータは残る", !connection.table_exists?(TABLE) && existing_rows == before)

    # MySQL の DDL は巻き戻らないため、表だけ作られ索引・外部キーの前に止まった状態(記録なし)から再実行する。
    connection.create_table(TABLE) do |t|
      t.bigint :customer_id, null: false
      t.bigint :project_thread_id, null: false
      t.bigint :last_read_chat_id, null: false
      t.timestamps
    end
    migrate_up
    check.call("途中失敗後: 表だけ先に作られ記録が無い状態からでも再実行でき、同じ構造になる", pending_versions.empty? && structure_ok?)

    puts(results.all? ? "結果: すべて OK" : "結果: NG あり")
    results.all?
  end

  def structure_checks(check)
    columns = column_rows
    expected = {
      "customer_id" => ["bigint", "NO"], "project_thread_id" => ["bigint", "NO"], "last_read_chat_id" => ["bigint", "NO"],
      "created_at" => ["datetime(6)", "NO"], "updated_at" => ["datetime(6)", "NO"]
    }
    actual = columns.slice(*expected.keys).transform_values { |type, nullable, _default| [type, nullable] }
    check.call("列: 型と NULL 可否が想定どおり", actual == expected && columns.size == expected.size + 1, actual.inspect)
    check.call("索引: (customer_id, project_thread_id) は一意、project_thread_id に索引", unique_pair? && single_index?("project_thread_id"), index_rows.inspect)
    check.call("外部キー: 会員・スレッドの行が消えると既読位置も消える(last_read_chat_id には付けない)", foreign_keys == EXPECTED_FKS, foreign_keys.inspect)
    check.call("表: InnoDB・utf8mb4", table_status == %w[InnoDB utf8mb4_0900_ai_ci], table_status.inspect)
  end

  def structure_ok?
    unique_pair? && single_index?("project_thread_id") && foreign_keys == EXPECTED_FKS && column_rows.size == 6
  end

  def app_checks(check)
    [Customer, ProjectThread, ProjectChat, ProjectThreadRead].each(&:reset_column_information)
    customer = Customer.find(1)
    thread = ProjectThread.find(1)

    read = ProjectThreadRead.advance!(customer: customer, thread: thread, chat_id: 2)
    check.call("アプリ: 初めての記録を作る", read.last_read_chat_id == 2 && ProjectThreadRead.count == 1)
    ProjectThreadRead.advance!(customer: customer, thread: thread, chat_id: 1)
    check.call("アプリ: 前の位置へは戻さない", ProjectThreadRead.last_read_chat_id_for(customer, thread) == 2)
    ProjectThreadRead.advance!(customer: customer, thread: thread, chat_id: 3)
    check.call("アプリ: 先へ進める", ProjectThreadRead.last_read_chat_id_for(customer, thread) == 3)

    duplicate = begin
      connection.execute("INSERT INTO #{TABLE} (customer_id, project_thread_id, last_read_chat_id, created_at, updated_at) VALUES (1, 1, 9, NOW(), NOW())")
      false
    rescue ActiveRecord::RecordNotUnique
      true
    end
    check.call("一意索引: 同じ会員・スレッドの2行目は入らない", duplicate)

    # 別の会員・スレッドで、同時に(別の接続から)作成と更新が重なっても1行にまとまり、一番進んだ位置になる。
    values = [10, 40, 20, 30, 50, 15, 45, 25]
    workers = values.map do |value|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ProjectThreadRead.advance!(customer: Customer.find(2), thread: ProjectThread.find(2), chat_id: value)
        end
      end
    end
    workers.each(&:join)
    rows = connection.select_rows("SELECT last_read_chat_id FROM #{TABLE} WHERE customer_id = 2 AND project_thread_id = 2")
    check.call("同時実行: 8本同時でも1行で、一番進んだ位置になる", rows == [[50]], rows.inspect)

    connection.execute("DELETE FROM project_chats WHERE project_thread_id = 2")
    connection.execute("DELETE FROM project_threads WHERE id = 2")
    check.call("外部キー: スレッドの行が消えると、そのスレッドの既読位置も消える(ほかは残る)",
               ProjectThreadRead.where(project_thread_id: 2).none? && ProjectThreadRead.where(project_thread_id: 1).count == 1)
    connection.execute("DELETE FROM customers WHERE id = 3")
    ProjectThreadRead.advance!(customer: Customer.find(1), thread: thread, chat_id: 3)
    check.call("外部キー: 会員の行が消えると、その会員の既読位置も消える", ProjectThreadRead.where(customer_id: 3).none?)

    connection.execute("DELETE FROM #{TABLE}")
    reseed!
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
      adapter: "mysql2", encoding: "utf8mb4", collation: "utf8mb4_0900_ai_ci",
      host: ENV["CHECK_MYSQL_HOST"], port: ENV.fetch("CHECK_MYSQL_PORT", 3306).to_i,
      username: ENV.fetch("CHECK_MYSQL_USER", "root"), password: ENV["CHECK_MYSQL_PASSWORD"],
      database: database, pool: 10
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

  # 本番と同じ main 時点のスキーマに、既存の会員・スレッド・投稿を入れる。
  def fresh_db!
    use_database(DB)
    ActiveRecord::Migration.suppress_messages { eval(base_schema, TOPLEVEL_BINDING) }
    ActiveRecord::SchemaMigration.create_table
    context.migrations.each do |m|
      next if m.version >= VERSION.to_i

      connection.execute("INSERT IGNORE INTO schema_migrations (version) VALUES ('#{m.version}')")
    end
    reseed!
  end

  # app_checks で消した行を戻す(戻し・再適用の比較を同じデータで行う)。
  def reseed!
    c = connection
    now = "'2026-01-01 00:00:00'"
    c.execute("SET FOREIGN_KEY_CHECKS=0")
    c.execute("INSERT IGNORE INTO domains (id, name, created_at, updated_at) VALUES (1, 'business', #{now}, #{now})")
    [1, 2, 3].each do |id|
      c.execute("INSERT IGNORE INTO customers (id, email, joined_on, created_at, updated_at) VALUES (#{id}, 'u#{id}@example.com', '2026-01-01', #{now}, #{now})")
    end
    c.execute("INSERT IGNORE INTO communities (id, domain_id, owner_id, name, created_at, updated_at) VALUES (1, 1, 1, 'c1', #{now}, #{now})")
    c.execute("INSERT IGNORE INTO projects (id, community_id, customer_id, title, description, created_at, updated_at) VALUES (1, 1, 1, 'p1', 'd1', #{now}, #{now})")
    [[1, "全体トーク", 1], [2, "日程調整", "NULL"]].each do |id, title, general|
      c.execute("INSERT IGNORE INTO project_threads (id, project_id, customer_id, title, general, last_posted_at, created_at, updated_at) " \
                "VALUES (#{id}, 1, 1, '#{title}', #{general}, '2026-11-01 10:00:00', #{now}, #{now})")
    end
    [1, 2, 3].each do |id|
      at = "'2026-11-0#{id} 10:00:00'"
      c.execute("INSERT IGNORE INTO project_chats (id, project_id, customer_id, body, content_format, project_thread_id, created_at, updated_at) " \
                "VALUES (#{id}, 1, 1, 'b#{id}', 0, #{id == 3 ? 2 : 1}, #{at}, #{at})")
    end
    c.execute("SET FOREIGN_KEY_CHECKS=1")
  end

  def existing_rows
    [
      connection.select_rows("SELECT id, email FROM customers ORDER BY id"),
      connection.select_rows("SELECT id, project_id, title FROM project_threads ORDER BY id"),
      connection.select_rows("SELECT id, project_thread_id, customer_id, body FROM project_chats ORDER BY id")
    ]
  end

  def column_rows
    connection.select_rows(<<~SQL).to_h { |name, type, nullable, default| [name, [type, nullable, default]] }
      SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}'
    SQL
  end

  def index_rows
    connection.select_rows(<<~SQL)
      SELECT INDEX_NAME, NON_UNIQUE, GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}' AND INDEX_NAME <> 'PRIMARY'
      GROUP BY INDEX_NAME, NON_UNIQUE ORDER BY INDEX_NAME
    SQL
  end

  def unique_pair?
    index_rows.any? { |_name, non_unique, columns| non_unique.to_i.zero? && columns == "customer_id,project_thread_id" }
  end

  def single_index?(column)
    index_rows.any? { |_name, _non_unique, columns| columns == column }
  end

  def foreign_keys
    connection.select_rows(<<~SQL)
      SELECT k.TABLE_NAME, k.COLUMN_NAME, k.REFERENCED_TABLE_NAME, r.DELETE_RULE
      FROM information_schema.KEY_COLUMN_USAGE k
      JOIN information_schema.REFERENTIAL_CONSTRAINTS r
        ON r.CONSTRAINT_SCHEMA = k.CONSTRAINT_SCHEMA AND r.CONSTRAINT_NAME = k.CONSTRAINT_NAME
      WHERE k.TABLE_SCHEMA = DATABASE() AND k.TABLE_NAME = '#{TABLE}' AND k.REFERENCED_TABLE_NAME IS NOT NULL
      ORDER BY k.COLUMN_NAME
    SQL
  end

  def table_status
    connection.select_rows(<<~SQL).first.to_a
      SELECT ENGINE, TABLE_COLLATION FROM information_schema.TABLES
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}'
    SQL
  end

  def dump_schema
    io = StringIO.new
    ActiveRecord::SchemaDumper.dump(connection, io)
    io.string
  end

  def table_block(schema, table)
    schema[/^  create_table "#{table}".*?^  end$/m].to_s
  end

  def foreign_key_lines(schema)
    schema.lines.map(&:strip).select { |line| line.start_with?("add_foreign_key \"#{TABLE}\"") }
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
exit(ProjectThreadReadsMysqlCheck.run ? 0 : 1)
