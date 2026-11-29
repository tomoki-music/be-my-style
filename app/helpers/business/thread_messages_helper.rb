module Business
  # スレッドの吹き出し表示・リアクション。
  module ThreadMessagesHelper
    # 投稿1件のリアクションの状態(件数・自分が付けた種類)。リアクションの更新(JSON)の応答にも使う。
    def business_reaction_summary(chat, customer)
      counts = chat.reactions.group(:reaction_type).count
      mine = chat.reactions.find_by(customer_id: customer.id)&.reaction_type
      business_reaction_summary_from(chat.id, counts, mine)
    end

    def business_reaction_summary_from(chat_id, counts, mine)
      {
        chat_id: chat_id,
        mine: mine,
        reactions: ProjectChatReaction::TYPES.map do |type, info|
          { type: type, emoji: info[:emoji], label: info[:label], count: counts.fetch(type, 0), mine: type == mine }
        end
      }
    end
  end
end
