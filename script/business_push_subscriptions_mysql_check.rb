# NAKAMA の Web Push の購読テーブル(20261130100000)を、使い捨ての MySQL で実際に適用して検証する。
# 本番・開発の DB には使わない。指定したサーバーに専用の DB を作り、終了時に削除する。
#
#   CHECK_MYSQL_HOST=127.0.0.1 CHECK_MYSQL_PORT=3306 CHECK_MYSQL_USER=root CONFIRM_DISPOSABLE=yes \
#     RAILS_ENV=test bundle exec rails runner script/business_push_subscriptions_mysql_check.rb
#
# 確認内容: 本番適用済みのスキーマ(BASE_COMMIT)+既存の会員から適用 / 列の型・NULL 可否・一意索引・外部キー(会員削除で消える) /
# 既存の会員はそのまま / アプリのコードから長い endpoint の登録・付け替えができ、同じ端末は一意索引で重複しない /
# db/schema.rb にも同じ定義がある / 再実行・戻し・途中失敗後の再適用。
# 後の PR でマイグレーションが増えても結果が変わらないよう、比べるのはこの変更の対象だけにしている。
# MySQL 8.4 以外では止まる(ALLOW_NON_84=1 で手順そのものの確認用に実行できる)。
require "open3"
require "stringio"

module BusinessPushSubscriptionsMysqlCheck
  # 本番に適用済みのスキーマ(schema version 20261129110000)を持つ main のコミット(PR #267 のマージ)。
  BASE_COMMIT = "88e9c58e".freeze
  BASE_VERSION = 20261129110000
  DB = "bms_business_push_subscriptions_check_tmp".freeze
  MIGRATIONS = Rails.root.join("db/migrate").to_s
  VERSION = "20261130100000".freeze
  TABLE = "business_push_subscriptions".freeze
  # Apple の endpoint は 200 文字前後。text 列なので、さらに長いものでも入ることを確かめる。
  LONG_ENDPOINT = ("https://web.push.apple.com/" + ("Q" * 1500)).freeze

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
    customers_before = customer_rows
    check.call("起点: 購読の表は無く、対象のマイグレーションだけが未適用",
               !connection.table_exists?(TABLE) && pending_versions == [VERSION], pending_versions.inspect)

    migrate_up
    check.call("適用: 成功し、未適用のマイグレーションが残らない", pending_versions.empty?)
    structure_checks(check)
    check.call("既存の会員: 行はそのまま", customer_rows == customers_before, customer_rows.size.to_s)

    app_checks(check)

    schema_rb = File.read(Rails.root.join("db/schema.rb"))
    dumped = dump_schema
    check.call("スキーマ: db/schema.rb の #{TABLE} が実際の表と同じ", table_block(schema_rb, TABLE) == table_block(dumped, TABLE) && table_block(dumped, TABLE).present?)
    expected_fks = foreign_key_lines(dumped)
    check.call("スキーマ: db/schema.rb の外部キーが実際の表と同じ", expected_fks.size == 1 && (expected_fks - foreign_key_lines(schema_rb)).empty?, expected_fks.inspect)

    migrate_up
    check.call("再実行: もう一度 migrate しても何も起きない", pending_versions.empty? && structure_ok?)

    ActiveRecord::Migration.suppress_messages { context.down(BASE_VERSION) }
    check.call("戻し: down で表だけ消え、既存の会員は残る", !connection.table_exists?(TABLE) && customer_rows == customers_before)

    # MySQL の DDL は巻き戻らないため、表だけ作られ索引・外部キーの前に止まった状態(記録なし)から再実行する。
    connection.create_table(TABLE) do |t|
      t.bigint :customer_id, null: false
      t.text :endpoint, null: false
      t.string :endpoint_digest, limit: 64, null: false
      t.string :p256dh, null: false
      t.string :auth, null: false
      t.string :user_agent
      t.datetime :last_delivered_at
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
      "customer_id" => ["bigint", "NO"], "endpoint" => ["text", "NO"], "endpoint_digest" => ["varchar(64)", "NO"],
      "p256dh" => ["varchar(255)", "NO"], "auth" => ["varchar(255)", "NO"], "user_agent" => ["varchar(255)", "YES"],
      "last_delivered_at" => ["datetime", "YES"], "created_at" => ["datetime(6)", "NO"], "updated_at" => ["datetime(6)", "NO"]
    }
    actual = columns.slice(*expected.keys).transform_values { |type, nullable, _default| [type, nullable] }
    check.call("列: 型と NULL 可否が想定どおり(endpoint は text、endpoint_digest は varchar(64))", actual == expected && columns.size == expected.size + 1, actual.inspect)
    check.call("索引: endpoint_digest は一意、customer_id に索引", unique_index?("endpoint_digest") && index_columns.include?("customer_id"), index_columns.inspect)
    check.call("外部キー: customer_id → customers(会員の行が消えると購読も消える)", foreign_keys == [%w[business_push_subscriptions customer_id customers CASCADE]], foreign_keys.inspect)
    check.call("表: InnoDB・utf8mb4", table_status == %w[InnoDB utf8mb4_0900_ai_ci], table_status.inspect)
  end

  def structure_ok?
    unique_index?("endpoint_digest") && index_columns.include?("customer_id") &&
      foreign_keys == [%w[business_push_subscriptions customer_id customers CASCADE]] && column_rows.size == 10
  end

  def app_checks(check)
    [Customer, BusinessPushSubscription].each(&:reset_column_information)
    keys = { p256dh: "B" * 87, auth: "A" * 22 }
    first = BusinessPushSubscription.register!(customer: Customer.find(1), endpoint: LONG_ENDPOINT, user_agent: "U" * 400, **keys)
    stored = connection.select_rows("SELECT CHAR_LENGTH(endpoint), endpoint_digest, CHAR_LENGTH(user_agent) FROM #{TABLE} WHERE id = #{first.id}").first
    check.call("アプリ: 長い endpoint をそのまま保存し、SHA-256 を endpoint_digest に入れる(User-Agent は 255 文字まで)",
               stored == [LONG_ENDPOINT.size, Digest::SHA256.hexdigest(LONG_ENDPOINT), 255], stored.inspect)

    moved = BusinessPushSubscription.register!(customer: Customer.find(2), endpoint: LONG_ENDPOINT, **keys)
    check.call("アプリ: 同じ端末を別の会員が登録すると、1行のまま付け替える", moved.id == first.id && BusinessPushSubscription.count == 1 && moved.reload.customer_id == 2)

    duplicate = begin
      connection.execute("INSERT INTO #{TABLE} (customer_id, endpoint, endpoint_digest, p256dh, auth, created_at, updated_at) VALUES (1, 'x', '#{stored[1]}', 'k', 'a', NOW(), NOW())")
      false
    rescue ActiveRecord::RecordNotUnique
      true
    end
    check.call("一意索引: 同じ endpoint_digest は入らない", duplicate)

    BusinessPushSubscription.register!(customer: Customer.find(3), endpoint: "https://fcm.googleapis.com/fcm/send/x", **keys)
    connection.execute("DELETE FROM customers WHERE id = 3")
    check.call("外部キー: 会員の行が消えると、その会員の購読も消える(ほかの会員の購読は残る)",
               BusinessPushSubscription.where(customer_id: 3).none? && BusinessPushSubscription.where(customer_id: 2).count == 1)

    connection.execute("DELETE FROM #{TABLE}")
    seed_customer(3)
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

  # 本番と同じ main 時点のスキーマに、既存の会員を入れる。
  def fresh_db!
    use_database(DB)
    ActiveRecord::Migration.suppress_messages { eval(base_schema, TOPLEVEL_BINDING) }
    ActiveRecord::SchemaMigration.create_table
    context.migrations.each do |m|
      next if m.version >= VERSION.to_i

      connection.execute("INSERT IGNORE INTO schema_migrations (version) VALUES ('#{m.version}')")
    end
    [1, 2, 3].each { |id| seed_customer(id) }
  end

  def seed_customer(id)
    connection.execute("INSERT INTO customers (id, email, joined_on, created_at, updated_at) VALUES (#{id}, 'u#{id}@example.com', '2026-01-01', '2026-01-01 00:00:00', '2026-01-01 00:00:00')")
  end

  def customer_rows
    connection.select_rows("SELECT id, email FROM customers ORDER BY id")
  end

  def column_rows
    connection.select_rows(<<~SQL).to_h { |name, type, nullable, default| [name, [type, nullable, default]] }
      SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}'
    SQL
  end

  def unique_index?(column)
    connection.select_values(<<~SQL).include?(0)
      SELECT NON_UNIQUE FROM information_schema.STATISTICS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}' AND COLUMN_NAME = '#{column}'
    SQL
  end

  def index_columns
    connection.select_values(<<~SQL).uniq
      SELECT COLUMN_NAME FROM information_schema.STATISTICS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}' AND INDEX_NAME <> 'PRIMARY'
      ORDER BY COLUMN_NAME
    SQL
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
exit(BusinessPushSubscriptionsMysqlCheck.run ? 0 : 1)
