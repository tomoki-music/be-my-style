# NAKAMA の個別メッセージ1件。本文(書式なし)・スタンプ・添付はスレッド投稿と同じ仕組み(BusinessChatContent)を使う。
# 添付の配信は Business::ChatAttachmentsController(会話の参加者だけ)を通す。
class BusinessDirectMessage < ApplicationRecord
  include BusinessChatContent

  belongs_to :conversation, class_name: "BusinessDirectConversation", foreign_key: :business_direct_conversation_id
  belongs_to :customer

  after_create_commit :touch_conversation

  private

  def touch_conversation
    conversation.update_column(:last_message_at, created_at)
  end
end
