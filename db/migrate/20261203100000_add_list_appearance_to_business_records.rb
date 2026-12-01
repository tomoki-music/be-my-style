require_relative "../../lib/migration_lock_wait_timeout"

class AddListAppearanceToBusinessRecords < ActiveRecord::Migration[6.1]
  include MigrationLockWaitTimeout

  # NAKAMA の一覧(コミュニティのタイル・プロジェクトのカード・スレッドの行)の見た目。すべて NULL 可で、NULL は「未設定=現在の見た目」。
  #   list_color  背景色のプリセットのキー(BusinessListAppearance::COLORS)
  #   list_icon   アイコンのプリセットのキー(BusinessListAppearance::ICONS)
  #   list_background_image_position_x / _y  背景画像(Active Storage の list_background_image)の表示位置(0〜100%)
  # 既存の行・カバー画像(community_image / project_image)は変えない。途中で失敗しても再実行できるよう、有無を確認してから足す。
  TABLES = %i[communities projects project_threads].freeze

  def up
    TABLES.each do |table|
      add_column table, :list_color, :string, limit: 20 unless column_exists?(table, :list_color)
      add_column table, :list_icon, :string, limit: 20 unless column_exists?(table, :list_icon)
      %w[x y].each do |axis|
        column = "list_background_image_position_#{axis}"
        add_column table, column, :decimal, precision: 5, scale: 2 unless column_exists?(table, column)
      end
    end
  end

  def down
    TABLES.each do |table|
      %w[list_background_image_position_y list_background_image_position_x list_icon list_color].each do |column|
        remove_column table, column if column_exists?(table, column)
      end
    end
  end
end
