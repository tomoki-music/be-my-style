module Chat
  # 個別チャット(DM)を「新しく始められるか」を判定する。プロフィールのボタン表示と
  # ChatRoomsController#create の認可で同じ判定を使い、表示とサーバー側のズレを防ぐ。
  #
  # 通常は相互フォローが条件。システム管理者(is_owner: admin)が送信者本人のときだけ
  # この条件を免除する。受信者側の権限は見ないため、管理者から着信した一般会員が
  # 相互フォローなしで新しい会話を始められるようにはならない。
  # 既にある会話への返信は Chat::ChatRoomAuthorization(参加者判定)に従う。
  class DirectChatStartPolicy
    def self.startable?(sender:, recipient:)
      new(sender, recipient).startable?
    end

    def initialize(sender, recipient)
      @sender = sender
      @recipient = recipient
    end

    def startable?
      return false if @sender.blank? || @recipient.blank?
      return false if @sender.id == @recipient.id
      return false if @sender.is_deleted || @recipient.is_deleted

      @sender.admin? || mutual_follow?
    end

    private

    def mutual_follow?
      Relationship.where(follower_id: @sender.id, followed_id: @recipient.id).exists? &&
        Relationship.where(follower_id: @recipient.id, followed_id: @sender.id).exists?
    end
  end
end
