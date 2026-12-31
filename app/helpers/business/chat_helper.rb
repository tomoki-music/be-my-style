module Business
  # タイムライン(CommunityPost) / プロジェクトチャット(ProjectChat)の本文・添付表示。
  module ChatHelper
    DOCUMENT_LABELS = {
      "pdf" => "PDF",
      "doc" => "Word", "docx" => "Word",
      "xls" => "Excel", "xlsx" => "Excel",
      "ppt" => "PowerPoint", "pptx" => "PowerPoint"
    }.freeze

    # 動画の圧縮(business/video_compressor.js)が読み込むライブラリ。アセットパイプラインの圧縮(Uglifier)は新しい文法を
    # 扱えないため、配布元のビルドをそのまま public に置く。更新するときはバージョンのフォルダごと入れ替える。
    VIDEO_COMPRESSOR_LIBRARY_PATH = "/vendor/mediabunny/1.66.8/mediabunny.min.js".freeze

    # スレッド投稿のメンション記法(個別の `customer:ID` と、参加者全員の `customer:all`)。
    BUSINESS_MENTION_REGEX = /\[@([^\]\n]*)\]\(customer:(\d+|all)\)/.freeze

    # 書式なしで入力された本文の中から、リンクにする URL。全角文字や空白・引用符・<> で区切る。
    PLAIN_TEXT_URL_REGEX = %r{https?://[A-Za-z0-9\-._~:/?#\[\]@!$&*+,;=%]+}.freeze

    # 現在の投稿(plain)は本文をすべて文字として表示し、改行と URL のリンクだけを付ける。
    # 書式ボタンがあった時期の投稿(markdown)と機能追加前の投稿(legacy)は、投稿当時と同じ表示方式のまま描画する。
    def business_chat_body(record)
      return "" if record.body.blank?

      if record.content_format_plain?
        mentions = record.is_a?(ProjectChat) ? record.mentioned_customers.index_by(&:id) : nil
        tag.div(business_chat_plain_text(record.body, mentions: mentions), class: "business-chat-plain")
      elsif record.content_format_markdown?
        html = Rails.cache.fetch(
          ["business_chat_markdown", Chat::MarkdownRenderer::CACHE_VERSION, record.cache_key_with_version],
          expires_in: 30.days
        ) { Chat::MarkdownRenderer.call(record.body) }
        tag.div(html, class: "markdown-body business-chat-markdown")
      elsif record.is_a?(CommunityPost)
        tag.div(markdown(record.body), class: "markdown-body")
      else
        simple_format(record.body)
      end
    end

    # 文字はすべてエスケープしてから、URL だけを a 要素にする(貼り付けた HTML は文字のまま表示される)。
    # mentions: スレッド投稿のメンションの記録({会員 ID => 会員})。渡されたときだけ、本文のメンション記法
    # `[@表示名](customer:ID)` を「@現在の名前」の目印にする。記録の無い相手(参加者でなかった人など)は「@投稿時の名前」の文字のまま。
    # @ALL(`[@ALL](customer:all)`)は「@ALL」の目印にする(通知の宛先は投稿時の参加者。Business::ProjectChats::SyncMentions)。
    def business_chat_plain_text(text, mentions: nil)
      normalized = text.to_s.gsub(/\r\n?/, "\n")
      parts = mentions ? business_chat_mention_parts(normalized, mentions) : [normalized]
      linked = safe_join(parts.flat_map { |part|
        next [part] if part.html_safe?

        part.split(/(#{PLAIN_TEXT_URL_REGEX})/).map { |piece|
          piece.match?(/\A#{PLAIN_TEXT_URL_REGEX}\z/) ? link_to(piece, piece, target: "_blank", rel: "noopener noreferrer nofollow") : piece
        }
      })
      simple_format(linked, {}, sanitize: false)
    end

    # 本文を「文字列」と「メンションの目印(html_safe)」の並びに分ける。
    def business_chat_mention_parts(text, mentions)
      parts = []
      cursor = 0
      text.scan(BUSINESS_MENTION_REGEX) do
        match = Regexp.last_match
        parts << text[cursor...match.begin(0)]
        customer = match[2] == "all" ? nil : mentions[match[2].to_i]
        parts << if match[2] == "all"
                   tag.span("@ALL", class: "ba-mention ba-mention--all", title: "参加者全員へのメンション")
                 elsif customer
                   tag.span("@#{customer_display_name(customer)}", class: "ba-mention", data: { "customer-id" => customer.id })
                 else
                   "@#{match[1]}"
                 end
        cursor = match.end(0)
      end
      parts << text[cursor..]
      parts.reject { |part| part.respond_to?(:empty?) && part.empty? }
    end

    def business_chat_file_path(attachment, thumbnail: false)
      business_chat_attachment_path(attachment.id, thumbnail ? { variant: "thumb" } : {})
    end

    # 動画・音声の長さ(検証で読み取った秒数)。「2:05」の形。不明なら nil。
    def business_media_duration(seconds)
      return if seconds.blank?

      total = seconds.to_d.ceil
      format("%<m>d:%<s>02d", m: total / 60, s: total % 60)
    end

    def business_chat_document_label(attachment)
      DOCUMENT_LABELS.fetch(attachment.filename.extension_without_delimiter.to_s.downcase, "資料")
    end

    REPLY_EXCERPT_LENGTH = 60

    # 返信先として見せる短い抜粋(入力欄の「〜さんへの返信」と、返信の吹き出しの引用)。書式・メンション記法は外した文字だけ。
    # 本文が無い投稿(画像・添付・スタンプだけ)は、何の投稿かが分かる言葉にする。
    def business_chat_reply_excerpt(chat)
      text = chat.body.present? ? chat.body_text.squish : ""
      return truncate(text, length: REPLY_EXCERPT_LENGTH) if text.present?
      return "スタンプ「#{chat.stamp_label}」" if chat.stamped?

      files = chat.attachments.attached? ? chat.attachments.to_a : []
      return "メッセージ" if files.empty?

      media = files.select { |file| BusinessChatContent.media?(file) }
      images = files.select { |file| BusinessChatContent.inline_image?(file) } - media
      return "画像（#{images.size}枚）" if images.size == files.size

      "添付ファイル（#{files.size}件）"
    end
  end
end
