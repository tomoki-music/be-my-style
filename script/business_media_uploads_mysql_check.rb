# NAKAMA の動画・音声の添付の記録テーブル(20261204100000)を、使い捨ての MySQL で実際に適用して検証する。
# 本番・開発の DB には使わない。指定したサーバーに専用の DB を作り、終了時に削除する。
#
#   CHECK_MYSQL_HOST=127.0.0.1 CHECK_MYSQL_PORT=3306 CHECK_MYSQL_USER=root CONFIRM_DISPOSABLE=yes \
#     RAILS_ENV=test bundle exec rails runner script/business_media_uploads_mysql_check.rb
#
# 確認内容: 本番適用済みのスキーマ(BASE_COMMIT)+既存の会員・ファイルから適用 / 列の型・NULL 可否・既定値・索引・外部キー /
# 既存の会員・ファイルはそのまま / アプリのコード(確保の条件付き UPDATE・未使用の絞り込み)が MySQL で動く /
# blob_id の一意索引・ファイルや会員の削除で記録が消える / db/schema.rb にも同じ定義がある /
# 再実行・戻し・戻した後の再適用・途中失敗後の再適用。
# 後の PR でマイグレーションが増えても結果が変わらないよう、比べるのはこの変更の対象だけにしている。
# MySQL 8.4 以外では止まる(ALLOW_NON_84=1 で手順そのものの確認用に実行できる)。
require "open3"
require "stringio"

module BusinessMediaUploadsMysqlCheck
  # 本番に適用済みのスキーマ(schema version 20261130100000)を持つ main のコミット(PR #269 のマージ)。
  BASE_COMMIT = "048f9d6e".freeze
  DB = "bms_business_media_uploads_check_tmp".freeze
  MIGRATIONS = Rails.root.join("db/migrate").to_s
  VERSION = "20261204100000".freeze
  TABLE = "business_media_uploads".freeze
  EXPECTED_COLUMNS = {
    "blob_id" => ["bigint", "NO", nil], "customer_id" => ["bigint", "NO", nil],
    "target_type" => ["varchar(40)", "NO", nil], "target_id" => ["bigint", "NO", nil],
    "kind" => ["int", "NO", nil], "status" => ["int", "NO", "0"], "byte_size" => ["bigint", "NO", nil],
    "duration_seconds" => ["decimal(8,2)", "YES", nil], "detected_format" => ["varchar(20)", "YES", nil],
    "rejection_reason" => ["varchar(255)", "YES", nil], "verified_at" => ["datetime", "YES", nil],
    "claimed_at" => ["datetime", "YES", nil], "verification_attempts" => ["int", "NO", "0"],
    "created_at" => ["datetime(6)", "NO", nil], "updated_at" => ["datetime(6)", "NO", nil]
  }.freeze
  EXPECTED_INDEXES = {
    "index_business_media_uploads_on_blob_id" => [0, %w[blob_id]],
    "index_business_media_uploads_on_customer_id_and_created_at" => [1, %w[customer_id created_at]],
    "index_business_media_uploads_on_status_and_created_at" => [1, %w[status created_at]]
  }.freeze
  EXPECTED_FKS = [
    %w[business_media_uploads blob_id active_storage_blobs CASCADE],
    %w[business_media_uploads customer_id customers CASCADE]
  ].freeze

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
    check.call("起点: 記録の表は無く、対象のマイグレーションだけが未適用",
               !connection.table_exists?(TABLE) && pending_versions == [VERSION], pending_versions.inspect)

    migrate_up
    check.call("適用: 成功し、未適用のマイグレーションが残らない", pending_versions.empty?)
    structure_checks(check)
    check.call("既存の会員・ファイル: 行はそのまま", existing_rows == before, before.map(&:size).inspect)

    app_checks(check)

    schema_rb = File.read(Rails.root.join("db/schema.rb"))
    dumped = dump_schema
    check.call("スキーマ: db/schema.rb の #{TABLE} が実際の表と同じ",
               table_block(schema_rb, TABLE) == table_block(dumped, TABLE) && table_block(dumped, TABLE).present?)
    expected_fks = foreign_key_lines(dumped)
    check.call("スキーマ: db/schema.rb の外部キーが実際の表と同じ",
               expected_fks.size == 2 && (expected_fks - foreign_key_lines(schema_rb)).empty?, expected_fks.inspect)

    migrate_up
    check.call("再実行: もう一度 migrate しても何も起きない", pending_versions.empty? && structure_ok?)

    # 対象のマイグレーションだけを戻す(後から main に入った他のマイグレーションには触れない)。
    ActiveRecord::Migration.suppress_messages { context.run(:down, VERSION.to_i) }
    check.call("戻し: down で表だけ消え、既存の会員・ファイルは残る",
               !connection.table_exists?(TABLE) && pending_versions == [VERSION] && existing_rows == before)

    migrate_up
    check.call("再適用: 戻した後にもう一度適用でき、同じ構造になる", pending_versions.empty? && structure_ok?)

    # MySQL の DDL は巻き戻らないため、表だけ作られ索引・外部キーの前に止まった状態(記録なし)から再実行する。
    ActiveRecord::Migration.suppress_messages { context.run(:down, VERSION.to_i) }
    connection.create_table(TABLE) do |t|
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
    migrate_up
    check.call("途中失敗後: 表だけ先に作られ記録が無い状態からでも再実行でき、同じ構造になる", pending_versions.empty? && structure_ok?)

    puts(results.all? ? "結果: すべて OK" : "結果: NG あり")
    results.all?
  end

  def structure_checks(check)
    columns = column_rows
    check.call("列: 型・NULL 可否・既定値が想定どおり(target_type は varchar(40)、claimed_at は NULL 可、verification_attempts は既定 0)",
               columns.except("id") == EXPECTED_COLUMNS, columns.except("id").inspect)
    check.call("索引: blob_id は一意、(customer_id, created_at)・(status, created_at)", indexes == EXPECTED_INDEXES, indexes.inspect)
    check.call("外部キー: blob_id → active_storage_blobs・customer_id → customers(どちらも削除で記録も消える)",
               foreign_keys == EXPECTED_FKS, foreign_keys.inspect)
    check.call("表: InnoDB・utf8mb4", table_status == %w[InnoDB utf8mb4_0900_ai_ci], table_status.inspect)
  end

  def structure_ok?
    column_rows.except("id") == EXPECTED_COLUMNS && indexes == EXPECTED_INDEXES && foreign_keys == EXPECTED_FKS
  end

  def app_checks(check)
    [Customer, ActiveStorage::Blob, BusinessMediaUpload].each(&:reset_column_information)
    insert_upload(1, blob_id: 1, customer_id: 1)
    insert_upload(2, blob_id: 2, customer_id: 2)

    first = BusinessMediaUpload.claim(1)
    second = BusinessMediaUpload.claim(1)
    check.call("アプリ: 確保(claimed_at の条件付き UPDATE)は1回だけ成功する", first == true && second == false, [first, second].inspect)

    connection.execute("UPDATE #{TABLE} SET claimed_at = UTC_TIMESTAMP() - INTERVAL 2 HOUR WHERE id = 1")
    check.call("アプリ: 確保から時間が経ったもの(送信の途中失敗)は確保し直せる", BusinessMediaUpload.claim(1) == true)

    connection.execute("INSERT INTO active_storage_attachments (name, record_type, record_id, blob_id, created_at) VALUES ('attachments', 'ProjectChat', 1, 2, UTC_TIMESTAMP())")
    check.call("アプリ: 未使用の絞り込み(添付になっていないもの)が MySQL で動く", BusinessMediaUpload.unattached.pluck(:id) == [1])
    check.call("アプリ: 添付先での絞り込みが動く", BusinessMediaUpload.where(target_type: "ProjectThread", target_id: 1).count == 2)

    duplicate = begin
      insert_upload(3, blob_id: 1, customer_id: 1)
      false
    rescue ActiveRecord::RecordNotUnique
      true
    end
    check.call("一意索引: 同じファイル(blob_id)の記録は2つ入らない", duplicate)

    connection.execute("DELETE FROM active_storage_attachments")
    connection.execute("DELETE FROM active_storage_blobs WHERE id = 1")
    check.call("外部キー: ファイルの行が消えると、その記録も消える(ほかの記録は残る)",
               BusinessMediaUpload.where(id: 1).none? && BusinessMediaUpload.where(id: 2).exists?)
    connection.execute("DELETE FROM customers WHERE id = 2")
    check.call("外部キー: 会員の行が消えると、その会員の記録も消える", BusinessMediaUpload.where(id: 2).none?)

    connection.execute("DELETE FROM #{TABLE}")
    seed_blob(1)
    seed_customer(2)
  end

  def insert_upload(id, blob_id:, customer_id:)
    connection.execute(<<~SQL)
      INSERT INTO #{TABLE} (id, blob_id, customer_id, target_type, target_id, kind, byte_size, created_at, updated_at)
      VALUES (#{id}, #{blob_id}, #{customer_id}, 'ProjectThread', 1, 0, 1000, UTC_TIMESTAMP(), UTC_TIMESTAMP())
    SQL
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

  # 本番と同じ main 時点のスキーマに、既存の会員・ファイルを入れる。
  def fresh_db!
    use_database(DB)
    ActiveRecord::Migration.suppress_messages { eval(base_schema, TOPLEVEL_BINDING) }
    ActiveRecord::SchemaMigration.create_table
    context.migrations.each do |m|
      next if m.version >= VERSION.to_i

      connection.execute("INSERT IGNORE INTO schema_migrations (version) VALUES ('#{m.version}')")
    end
    [1, 2, 3].each { |id| seed_customer(id) }
    [1, 2].each { |id| seed_blob(id) }
  end

  def seed_customer(id)
    connection.execute("INSERT INTO customers (id, email, joined_on, created_at, updated_at) VALUES (#{id}, 'u#{id}@example.com', '2026-01-01', '2026-01-01 00:00:00', '2026-01-01 00:00:00')")
  end

  def seed_blob(id)
    connection.execute(<<~SQL)
      INSERT INTO active_storage_blobs (id, `key`, filename, content_type, metadata, service_name, byte_size, checksum, created_at)
      VALUES (#{id}, 'key#{id}', 'clip#{id}.mp4', 'video/mp4', '{"analyzed":true}', 'test', 1000, 'x', '2026-01-01 00:00:00')
    SQL
  end

  def existing_rows
    [connection.select_rows("SELECT id, email FROM customers ORDER BY id"),
     connection.select_rows("SELECT id, `key` FROM active_storage_blobs ORDER BY id")]
  end

  def column_rows
    connection.select_rows(<<~SQL).to_h { |name, type, nullable, default| [name, [type, nullable, default]] }
      SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}'
    SQL
  end

  # { 索引名 => [NON_UNIQUE, [列...]] }(主キーを除く)
  def indexes
    rows = connection.select_rows(<<~SQL)
      SELECT INDEX_NAME, NON_UNIQUE, COLUMN_NAME FROM information_schema.STATISTICS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '#{TABLE}' AND INDEX_NAME <> 'PRIMARY'
      ORDER BY INDEX_NAME, SEQ_IN_INDEX
    SQL
    rows.group_by(&:first).transform_values { |list| [list.first[1].to_i, list.map(&:last)] }
        .reject { |name, _| name.end_with?("_fk") || name.start_with?("fk_rails_") }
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
exit(BusinessMediaUploadsMysqlCheck.run ? 0 : 1)
