#!/usr/bin/env bash
# PR で追加・変更・改名された db/migrate/*.rb を、1本ずつ別プロセスで読み込んで確認する(Required checks から呼ぶ)。
#
#   script/check_changed_migrations.sh <base SHA> <head SHA>
#
# 比較範囲は base と head の分岐点(merge-base)から head まで(PR で変えたファイルだけ)。両 SHA と
# その履歴は呼び出し側で取得しておく。読み込むのは作業ツリーのファイル(CI では PR をマージした結果)。
# 対象が無ければ正常終了する。差分の取得・各ファイルの確認のどれかが失敗したら、終了コード 1 で終える。
# 確認の範囲は script/check_migration_loadable.rb を参照(マイグレーションは実行しない)。
set -euo pipefail

base_sha="${1:?base SHA を指定してください}"
head_sha="${2:?head SHA を指定してください}"

for sha in "$base_sha" "$head_sha"; do
  if ! git cat-file -e "${sha}^{commit}" 2>/dev/null; then
    echo "NG  コミット ${sha} がありません(履歴の取得を確認してください)" >&2
    exit 1
  fi
done

if ! merge_base="$(git merge-base "$base_sha" "$head_sha")"; then
  echo "NG  ${base_sha} と ${head_sha} の分岐点を求められません(履歴の取得を確認してください)" >&2
  exit 1
fi

if ! changed="$(git diff --name-only --diff-filter=AMR "$merge_base" "$head_sha" -- 'db/migrate/*.rb')"; then
  echo "NG  差分を取得できませんでした" >&2
  exit 1
fi

if [ -z "$changed" ]; then
  echo "対象なし: この PR で追加・変更されたマイグレーションはありません(${merge_base:0:8}..${head_sha:0:8})"
  exit 0
fi

echo "対象(${merge_base:0:8}..${head_sha:0:8}):"
echo "$changed" | sed 's/^/  /'

status=0
while IFS= read -r file; do
  if ! bundle exec rails runner script/check_migration_loadable.rb "$file"; then
    status=1
  fi
done <<< "$changed"

if [ "$status" -ne 0 ]; then
  echo "マイグレーションの読み込み確認に失敗しました。上の NG を確認してください。" >&2
fi
exit "$status"
