# NAKAMA の個別メッセージ(会話の一覧・会話・開始)。会話は2人の組につき1つ。
# 開始・送信の可否は Business::DirectMessages::Policy で判定する(画面のボタンと同じ条件)。
class Business::DirectMessagesController < ApplicationController
  include BusinessAccessControl

  layout "business"

  before_action :require_business_eligible!
  before_action :set_conversation, only: [:show]

  def index
    @conversations = BusinessDirectConversation.for_customer(current_customer)
      .where.not(last_message_at: nil)
      .includes(customer_low: { profile_image_attachment: :blob }, customer_high: { profile_image_attachment: :blob })
      .order(last_message_at: :desc)
  end

  def show
    @partner = @conversation.partner_for(current_customer)
    @messages = @conversation.messages.includes(customer: { profile_image_attachment: :blob }).with_attached_attachments
    @can_post = Business::DirectMessages::Policy.can_post?(@conversation, current_customer)
    @new_message = BusinessDirectMessage.new
    @conversation.mark_read!(current_customer)
  end

  # 相手のプロフィールなどの「メッセージを送る」から。既に会話があればそれを開く(二重に作らない)。
  def create
    recipient = Customer.find_by(id: params[:customer_id])
    existing = recipient && BusinessDirectConversation.between(current_customer, recipient)
    return redirect_to(business_direct_message_path(existing)) if existing && Business::DirectMessages::Policy.can_post?(existing, current_customer)

    unless Business::DirectMessages::Policy.can_start?(current_customer, recipient)
      return redirect_back(fallback_location: business_direct_messages_path, alert: "この方には個別メッセージを送れません。")
    end

    redirect_to business_direct_message_path(BusinessDirectConversation.find_or_start!(current_customer, recipient))
  end

  private

  def require_business_eligible!
    return if current_customer.business_eligible?

    redirect_to business_join_path
  end

  # 参加していない会話は、存在も推測されないよう見つからない扱いにする。
  def set_conversation
    @conversation = BusinessDirectConversation.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @conversation.participant?(current_customer)
  end
end
