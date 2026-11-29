class Admin::DirectChatsController < ApplicationController
  # 管理画面TOPのメンバー一覧から、相手との個別会話(DM)を開く。
  # 送信者は会員アカウントなので、管理画面ログイン(Admin)に加えて、
  # システム管理者(is_owner: admin)の会員アカウントでもログインしていることを求める。
  # 部屋を開く(無ければ作る)だけで、メッセージは送らない。
  before_action :authenticate_admin!

  def create
    recipient = Customer.find(params[:customer_id])

    unless current_customer&.admin?
      return redirect_to admin_homes_top_path, alert: "個別メッセージは、システム管理者の会員アカウントでもログインしているときに使えます。"
    end

    chat_room = Chat::DirectChatRoomOpener.call(sender: current_customer, recipient: recipient)
    return redirect_to admin_homes_top_path, alert: "この会員とは個別メッセージを始められません。" unless chat_room

    redirect_to public_chat_room_path(chat_room, customer_id: recipient.id)
  end
end
