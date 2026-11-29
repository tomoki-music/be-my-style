module Chat
  # 2人の個別チャット(DM)の chat_room を返す。既にあればそれを再利用し、無ければ
  # DirectChatStartPolicy で開始できる場合だけ作る。開始できない相手・退会済み・自分自身は nil。
  # 公開側の「チャットする」と管理画面の「個別メッセージ」で共用し、同じ相手との会話が重複しないようにする。
  # 部屋を開く(作る)だけで、メッセージは送らない。
  class DirectChatRoomOpener
    def self.call(sender:, recipient:)
      new(sender, recipient).call
    end

    def initialize(sender, recipient)
      @sender = sender
      @recipient = recipient
    end

    def call
      return if @sender.blank? || @recipient.blank?
      return if @sender.id == @recipient.id || @recipient.is_deleted

      existing_room || create_room
    end

    private

    # 相手の DM 用の行(community_id: nil)があり、自分も参加している chat_room。
    def existing_room
      sender_room_ids = ChatRoomCustomer.where(customer_id: @sender.id).select(:chat_room_id)
      ChatRoomCustomer
        .where(chat_room_id: sender_room_ids, customer_id: @recipient.id, community_id: nil)
        .order(:id)
        .first&.chat_room
    end

    def create_room
      return unless DirectChatStartPolicy.startable?(sender: @sender, recipient: @recipient)

      ChatRoom.transaction do
        ChatRoom.create!.tap do |chat_room|
          ChatRoomCustomer.create!(customer_id: @sender.id, chat_room_id: chat_room.id)
          ChatRoomCustomer.create!(customer_id: @recipient.id, chat_room_id: chat_room.id)
        end
      end
    end
  end
end
