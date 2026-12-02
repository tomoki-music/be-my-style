module Business
  # NAKAMA の一覧の見た目(BusinessListAppearance)を、一覧の要素の class / style とアイコンにする。未設定なら何も足さない。
  module ListAppearanceHelper
    # 一覧の要素に足す HTML 属性({ class:, style: })。未設定なら空のハッシュ(現在の見た目のまま)。
    # 背景画像は CSS の背景にし、同じ色をほぼ不透明で重ねて文字・状態・ボタンを読みやすく保つ(business/atelier/list_appearance.scss)。
    # background_image: false のときは画像を背景に敷かない(スレッドは同じ画像をイメージ画像として別に出す)。
    def business_list_appearance_attributes(record, background_image: true)
      return {} unless record.respond_to?(:list_appearance?) && record.list_appearance?

      classes = []
      styles = []
      use_image = background_image && record.list_background_image.attached?
      classes << "ba-appearance" if record.list_color.present? || use_image
      classes << "ba-appearance--#{record.list_color}" if record.list_color.present?
      if use_image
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

    # スレッドのイメージ画像。スレッドでは一覧の背景画像(list_background_image)をこの用途に使う。
    # 未設定なら nil(画像枠を出さない)。表示枠の CSS 側に object-fit: cover がある前提で、保存した表示位置を効かせる。
    def business_thread_image_tag(thread, class_name:)
      return unless thread.respond_to?(:list_background_image) && thread.list_background_image.attached?

      attachment = thread.list_background_image
      source = attachment.variable? ? attachment.variant(resize_to_limit: [400, 400]) : attachment
      image_tag source, class: class_name, alt: "", loading: "lazy", style: image_position_style(thread, :list_background_image)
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
