module Business
  # NAKAMA の一覧の見た目(BusinessListAppearance)を、一覧の要素の class / style とアイコンにする。未設定なら何も足さない。
  module ListAppearanceHelper
    # 一覧の要素に足す HTML 属性({ class:, style: })。未設定なら空のハッシュ(現在の見た目のまま)。
    # 背景画像は CSS の背景にし、同じ色をほぼ不透明で重ねて文字・状態・ボタンを読みやすく保つ(business/atelier/list_appearance.scss)。
    def business_list_appearance_attributes(record)
      return {} unless record.respond_to?(:list_appearance?) && record.list_appearance?

      classes = []
      styles = []
      classes << "ba-appearance" if record.list_color.present? || record.list_background_image.attached?
      classes << "ba-appearance--#{record.list_color}" if record.list_color.present?
      if record.list_background_image.attached?
        classes << "ba-appearance--image"
        styles << "--ba-appearance-image: url('#{business_list_background_url(record)}');"
        position = record.list_background_image_object_position
        styles << "--ba-appearance-position: #{position};" if position
      end
      { class: classes.presence, style: styles.join(" ").presence }.compact
    end

    # 名前の前に置くアイコン(絵文字)。読み上げでは名前の前に「(アイコンの名前)」と読ませない(装飾として扱う)。
    def business_list_icon(record, class_name: "ba-appearance-icon")
      emoji = record.respond_to?(:list_icon_emoji) && record.list_icon_emoji
      return unless emoji

      tag.span(emoji, class: class_name, "aria-hidden": "true", title: record.list_icon_label)
    end

    private

    # 一覧では小さく表示するため縮小した画像を使う(変換できない環境では元の画像)。
    # ファイル名の ' ( ) などは URL に残るため、CSS の url('...') を壊さないよう % で表す。
    def business_list_background_url(record)
      attachment = record.list_background_image
      url = attachment.variable? ? url_for(attachment.variant(resize_to_limit: [1200, 1200])) : url_for(attachment)
      url.gsub(/['"()\\\s]/) { |char| format("%%%02X", char.ord) }
    end
  end
end
