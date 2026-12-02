# 個別メッセージの送信(始めた運営者・受け取ったメンバーの両方)。会話が有効な間だけ送れる(Business::DirectMessages::Policy)。
class Business::DirectMessagePostsController < ApplicationController
  include BusinessChatSubmission

  def create
    conversation = BusinessDirectConversation.find(params[:direct_message_id])
    raise ActiveRecord::RecordNotFound unless conversation.participant?(current_customer)

    unless Business::DirectMessages::Policy.can_post?(conversation, current_customer)
      return redirect_to(business_direct_message_path(conversation), alert: "この会話には送信できません（相手との参加関係が無くなったか、退会しています）。")
    end

    attributes = business_chat_attributes(:business_direct_message, media_target: conversation)
    return redirect_after_business_chat_failure(business_direct_message_path(conversation), business_chat_too_many_files_message) if attributes.nil?

    message = conversation.messages.build(attributes.merge(customer: current_customer))
    if message.save
      conversation.mark_read!(current_customer)
      Business::DirectMessages::Notify.call(message)
      redirect_to business_direct_message_path(conversation, anchor: "dm-message-#{message.id}"), notice: "送信しました"
    else
      redirect_after_business_chat_failure(business_direct_message_path(conversation), business_chat_error_message(message))
    end
  end
end
