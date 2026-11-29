module Business
  module ProjectChats
    # スレッド投稿へのリアクションを付ける・切り替える・取り消す。1人が1投稿に付けられるのは1種類だけ。
    #   付けていない        → 選んだ種類を付ける
    #   同じ種類を付けている → 取り消す
    #   別の種類を付けている → 選んだ種類に切り替える
    # 権限(投稿を閲覧・操作できる参加者か)の確認は呼び出し側(コントローラー)で行う。
    class ToggleReaction
      Result = Struct.new(:status, :reaction, keyword_init: true)

      def self.call(chat:, customer:, reaction_type:)
        new(chat, customer, reaction_type).call
      end

      def initialize(chat, customer, reaction_type)
        @chat = chat
        @customer = customer
        @reaction_type = reaction_type.to_s
      end

      def call
        return Result.new(status: :invalid) unless ProjectChatReaction::TYPES.key?(@reaction_type)

        attempts = 0
        begin
          ProjectChatReaction.transaction(requires_new: true) { toggle }
        rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
          # 同じ人が同時に押した(連打・複数タブ)。もう一方の保存の後の状態からやり直す。
          attempts += 1
          retry if attempts < 2
          Result.new(status: :conflict)
        end
      end

      private

      def toggle
        reaction = ProjectChatReaction.lock.find_by(project_chat_id: @chat.id, customer_id: @customer.id)
        if reaction.nil?
          Result.new(status: :added, reaction: ProjectChatReaction.create!(project_chat: @chat, customer: @customer, reaction_type: @reaction_type))
        elsif reaction.reaction_type == @reaction_type
          reaction.destroy!
          Result.new(status: :removed)
        else
          reaction.update!(reaction_type: @reaction_type)
          Result.new(status: :changed, reaction: reaction)
        end
      end
    end
  end
end
