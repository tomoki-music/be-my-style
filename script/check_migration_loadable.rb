# マイグレーション1本を読み込めるかの確認(Required checks の「Migration load check」から呼ぶ)。
#
#   bin/rails runner script/check_migration_loadable.rb db/migrate/20261129100000_create_xxx.rb
#
# 確認すること: ファイル名の形式、Ruby の構文、読み込み時に参照する定数(require_relative の漏れなど)、
# ファイル名から決まるクラスが ActiveRecord::Migration のサブクラスとして定義されること。
# マイグレーションは実行しない(up/down/change を呼ばない)。読み込み中に SQL が実行されたら失敗にする。
# そのため、DDL・SQL のエラー(MySQL での実行時エラーなど)はこの確認では検出できない。
#
# 1回の起動で1ファイルだけを確認すること。同じプロセスで先に読んだ別のマイグレーションが
# require した部品に助けられて、抜けを見逃さないため(script/check_changed_migrations.sh が1本ずつ起動する)。
FILE_NAME_PATTERN = /\A(\d{14})_([a-z0-9_]+)\.rb\z/.freeze

def fail_check(path, message)
  warn "NG  #{path}: #{message}"
  exit 1
end

path = ARGV.fetch(0) { abort "使い方: bin/rails runner #{__FILE__} db/migrate/<version>_<name>.rb" }
match = File.basename(path).match(FILE_NAME_PATTERN)
fail_check(path, "ファイル名が <14桁の version>_<小文字・数字・_>.rb の形式ではありません") unless match
fail_check(path, "ファイルがありません") unless File.file?(path)

class_name = match[2].camelize
fail_check(path, "読み込む前からクラス #{class_name} が定義されています(1プロセス1ファイルで確認してください)") if Object.const_defined?(class_name, false)

queries = []
subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
  queries << payload[:sql] unless payload[:name] == "SCHEMA"
end

begin
  load File.expand_path(path)
rescue SyntaxError, ScriptError, StandardError => e
  fail_check(path, "読み込みに失敗しました: #{e.class}: #{e.message.lines.first&.strip}")
ensure
  ActiveSupport::Notifications.unsubscribe(subscriber)
end

fail_check(path, "読み込み中に SQL が実行されました(マイグレーションの読み込みで DB を触らないでください): #{queries.first}") if queries.any?

klass = Object.const_get(class_name, false) if Object.const_defined?(class_name, false)
fail_check(path, "クラス #{class_name} が定義されていません(ファイル名とクラス名を合わせてください)") unless klass
fail_check(path, "クラス #{class_name} が ActiveRecord::Migration のサブクラスではありません") unless klass.is_a?(Class) && klass < ActiveRecord::Migration

puts "OK  #{path} (#{class_name})"
