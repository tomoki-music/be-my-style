# NAKAMA の一覧(コミュニティのタイル・プロジェクトのカード・スレッドの行)で見分けやすくするための見た目の設定。
# 背景色(プリセット)・アイコン(絵文字のプリセット)・背景画像(任意)。どれも未設定(NULL)なら現在の見た目のまま。
# 背景画像は詳細画面のカバー画像(community_image / project_image)とは別の添付なので、カバーを上書きしない。
# 表示は Business::ListAppearanceHelper、編集は business/shared/_list_appearance_fields。
# 設定できる人は各対象の既存の編集権限(コントローラーの before_action)に従う。
module BusinessListAppearance
  extend ActiveSupport::Concern

  # キー => 表示名・背景色・背景画像に重ねる色(文字を読みやすくするため、同じ色をほぼ不透明で重ねる)。
  COLORS = {
    "sky" => { label: "空色", bg: "#e6f5fc", overlay: "rgba(230, 245, 252, 0.88)" },
    "blue" => { label: "青", bg: "#e3ecfc", overlay: "rgba(227, 236, 252, 0.88)" },
    "mint" => { label: "ミント", bg: "#e2f4ea", overlay: "rgba(226, 244, 234, 0.88)" },
    "lemon" => { label: "レモン", bg: "#fff5cc", overlay: "rgba(255, 245, 204, 0.88)" },
    "peach" => { label: "ピーチ", bg: "#fde7da", overlay: "rgba(253, 231, 218, 0.88)" },
    "rose" => { label: "ローズ", bg: "#fce4ec", overlay: "rgba(252, 228, 236, 0.88)" },
    "lavender" => { label: "ラベンダー", bg: "#ece6fb", overlay: "rgba(236, 230, 251, 0.88)" },
    "gray" => { label: "グレー", bg: "#eceff3", overlay: "rgba(236, 239, 243, 0.88)" }
  }.freeze

  # キー => 絵文字・読み上げ用の名前。
  ICONS = {
    "music" => { emoji: "🎵", label: "音楽" },
    "guitar" => { emoji: "🎸", label: "ギター" },
    "mic" => { emoji: "🎤", label: "マイク" },
    "megaphone" => { emoji: "📣", label: "お知らせ" },
    "bulb" => { emoji: "💡", label: "アイデア" },
    "rocket" => { emoji: "🚀", label: "ロケット" },
    "target" => { emoji: "🎯", label: "ねらい" },
    "calendar" => { emoji: "📅", label: "予定" },
    "memo" => { emoji: "📝", label: "メモ" },
    "camera" => { emoji: "📸", label: "写真" },
    "palette" => { emoji: "🎨", label: "デザイン" },
    "sprout" => { emoji: "🌱", label: "はじまり" },
    "handshake" => { emoji: "🤝", label: "協力" },
    "coffee" => { emoji: "☕", label: "雑談" },
    "house" => { emoji: "🏠", label: "地域" },
    "star" => { emoji: "⭐", label: "注目" },
    "question" => { emoji: "❓", label: "質問" },
    "book" => { emoji: "📚", label: "学び" }
  }.freeze

  BACKGROUND_CONTENT_TYPES = %w[image/png image/jpeg image/gif image/webp].freeze
  BACKGROUND_MAX_SIZE = 10.megabytes

  included do
    include ImagePositionable unless include?(ImagePositionable)

    has_one_attached :list_background_image
    image_position_for :list_background_image

    # 編集画面の「背景画像を削除する」。保存に成功したときだけ外す。
    attribute :remove_list_background_image, :boolean, default: false

    # デプロイ中(コードを置き換えてから db:migrate が終わるまで)は列が無い。その間の保存(cron など)を止めないよう、
    # 列があるときだけ整え・検証する。
    before_validation :normalize_list_appearance, if: :list_appearance_columns?
    validates :list_color, inclusion: { in: COLORS.keys }, allow_nil: true, if: :list_appearance_columns?
    validates :list_icon, inclusion: { in: ICONS.keys }, allow_nil: true, if: :list_appearance_columns?
    validate :list_background_image_must_be_image
    after_save :remove_list_background_image_if_requested
  end

  def list_appearance_columns?
    has_attribute?(:list_color) && has_attribute?(:list_icon)
  end

  def list_appearance?
    return false unless list_appearance_columns?

    list_color.present? || list_icon.present? || list_background_image.attached?
  end

  def list_icon_emoji
    list_appearance_columns? ? ICONS.dig(list_icon, :emoji) : nil
  end

  def list_icon_label
    list_appearance_columns? ? ICONS.dig(list_icon, :label) : nil
  end

  private

  def normalize_list_appearance
    self.list_color = list_color.presence
    self.list_icon = list_icon.presence
  end

  def list_background_image_must_be_image
    return unless attachment_changes.key?("list_background_image") && list_background_image.attached?

    blob = list_background_image.blob
    errors.add(:list_background_image, "は PNG・JPEG・GIF・WebP の画像を選んでください") unless BACKGROUND_CONTENT_TYPES.include?(blob.content_type)
    errors.add(:list_background_image, "は10MB以下の画像を選んでください") if blob.byte_size.to_i > BACKGROUND_MAX_SIZE
  end

  # 新しい画像を選んだときは、削除の指定より新しい画像を優先する。
  def remove_list_background_image_if_requested
    return unless remove_list_background_image
    return if attachment_changes.key?("list_background_image")

    self.remove_list_background_image = false
    return unless list_background_image.attached?

    list_background_image.purge_later
    position_columns = %w[list_background_image_position_x list_background_image_position_y].select { |column| has_attribute?(column) }
    update_columns(position_columns.index_with(nil)) if position_columns.any?
  end
end
