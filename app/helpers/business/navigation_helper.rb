module Business
  # ログイン後の Business 画面の全体ナビゲーション(PC の左ナビ / SP の下部ナビ・メニュー)。
  # 項目は既存の画面だけで、表示してよいかの判定(投稿のプラン制限など)も既存の feature_available? に揃える。
  module NavigationHelper
    def business_nav_items(unread_count)
      [
        { key: :home, label: "ホーム", icon: "fa-house", path: business_root_path },
        # コミュニティの一覧(/business/communities)はナビに出さず、ホームの「参加中のコミュニティ」から開く。
        { key: :messages, label: "メッセージ（個別）", label_lines: %w[メッセージ （個別）], icon: "fa-envelope", path: business_direct_messages_path },
        { key: :projects, label: "プロジェクト", icon: "fa-layer-group", path: business_projects_path },
        # ビジネス投稿の一覧はタイムラインだけ(旧「投稿」一覧は転送)。作成・詳細・編集もタイムラインに含める。
        { key: :timeline, label: "タイムライン", icon: "fa-stream", path: business_timeline_path },
        { key: :notifications, label: "通知", icon: "fa-bell", path: business_notifications_path,
          badge: unread_count, data: { turbolinks: false } },
        { key: :help, label: "使い方", icon: "fa-circle-question", path: business_help_path }
      ]
    end

    # ナビの表示名。長い名前(label_lines)は、幅の狭い下部ナビ・縮約した左ナビでは決めた位置で2行にする(shell.scss)。
    def business_nav_label(item)
      return item[:label] unless item[:label_lines]

      safe_join(item[:label_lines].map { |line| tag.span(line, class: "ba-nav-label-line") })
    end

    # SP の下部ナビに常時出す項目。残り(タイムライン・使い方・アカウント)は「メニュー」にまとめる。
    BOTTOM_NAV_KEYS = %i[home messages projects notifications].freeze

    def business_bottom_nav_items(items)
      items.select { |item| BOTTOM_NAV_KEYS.include?(item[:key]) }
    end

    def business_menu_nav_items(items)
      items.reject { |item| BOTTOM_NAV_KEYS.include?(item[:key]) }
    end

    # 現在地。プロジェクト配下(スレッドを含む)は「プロジェクト」、コミュニティの画面に当たる項目はナビに無い。
    def business_nav_section
      case controller_name
      when "homes" then :home
      when "projects", "project_threads" then :projects
      when "posts" then :timeline
      when "helps" then :help
      when "notifications" then :notifications
      when "direct_messages" then :messages
      when "customers", "notification_settings" then :account
      end
    end

    def business_nav_current?(key)
      business_nav_section == key
    end

    def business_nav_badge_label(count)
      count.to_i.positive? ? "（未読#{count}件）" : ""
    end

    # 画像が無いコミュニティ・プロジェクトの代替表示に使う頭文字と色。色は id から決め、表示のたびに変わらないようにする。
    MONOGRAM_TONES = %w[blue peach sky mist].freeze

    def business_monogram(name, id: nil, size: nil, shape: :circle)
      initial = name.to_s.strip[0].presence || "?"
      tone = MONOGRAM_TONES[id.to_i % MONOGRAM_TONES.size]
      classes = ["ba-monogram", "ba-monogram--#{tone}", "ba-monogram--#{shape}"]
      classes << "ba-monogram--#{size}" if size
      tag.span(initial, class: classes, "aria-hidden": "true")
    end

    # 丸いコミュニティ画像。画像が無ければ頭文字で代替する。
    def business_community_avatar(community, size: nil)
      if community.community_image.attached?
        classes = ["ba-avatar", "ba-avatar--image"]
        classes << "ba-avatar--#{size}" if size
        positioned_image_tag community, :community_image, class: classes, alt: "", loading: "lazy"
      else
        business_monogram(community.name, id: community.id, size: size)
      end
    end
  end
end
