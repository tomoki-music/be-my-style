module Business
  module ProjectChats
    # スレッド投稿の本文にあるメンション記法 `[@表示名](customer:ID)` から、メンションの記録(ProjectChatMention)を作る。
    # 記録するのは、投稿した時点でそのプロジェクトの参加者(スレッド投稿の通知先と同じ人。投稿者本人は除く)だけ。
    # 参加していない人・アクセス停止中・退会済みの ID を本文に書いても、記録・通知・メンションの表示にはならない。
    # 通知はメンション専用には作らず、同じ投稿の通常の通知(NotifyPost)の中で「メンションされた」と分かるように出す。
    #
    # @ALL(`[@ALL](customer:all)`)は、投稿した時点の参加者全員(上と同じ宛先)をメンションとして記録する。
    # 個別のメンションと重なっても記録は1人1件((project_chat_id, customer_id) の一意制約)、通知も投稿1件・1人につき1件。
    # 使えるのはその投稿をできる人(= スレッドへ投稿できる参加者)。
    class SyncMentions
      MAX_MENTIONS = 20
      ALL_REGEX = /\[@[^\]\n]*\]\(customer:all\)/.freeze

      def self.call(chat)
        new(chat).call
      end

      def initialize(chat)
        @chat = chat
      end

      # 戻り値: メンションとして記録した会員の ID
      def call
        ids = self.class.mentioned_ids(@chat.body)
        all = self.class.mentions_all?(@chat.body)
        return [] if ids.empty? && !all

        recipient_ids = @chat.project.thread_post_notification_recipients(except: @chat.customer).map(&:id)
        eligible_ids = all ? recipient_ids : recipient_ids & ids
        eligible_ids.each do |customer_id|
          ProjectChatMention.transaction(requires_new: true) do
            ProjectChatMention.create!(project_chat: @chat, customer_id: customer_id)
          end
        rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
          next
        end
        eligible_ids
      end

      def self.mentions_all?(body)
        ALL_REGEX.match?(body.to_s)
      end

      def self.mentioned_ids(body)
        body.to_s.scan(Chat::MarkdownRenderer::MENTION_REGEX).map { |(_name, id)| id.to_i }.uniq.first(MAX_MENTIONS)
      end
    end
  end
end
