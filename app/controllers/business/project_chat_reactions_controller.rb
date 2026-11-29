# スレッド投稿へのリアクション。投稿を閲覧・操作できるプロジェクトの参加者だけが付けられる。
class Business::ProjectChatReactionsController < ApplicationController
  include BusinessAccessControl

  before_action :set_project
  before_action :require_business_project_participant!

  def update
    thread = @project.project_threads.find(params[:thread_id])
    chat = thread.project_chats.find(params[:project_chat_id])
    result = Business::ProjectChats::ToggleReaction.call(chat: chat, customer: current_customer, reaction_type: params[:reaction_type])

    respond_to do |format|
      format.json do
        if result.status.in?(%i[invalid conflict])
          render json: { error: "リアクションを保存できませんでした" }, status: :unprocessable_entity
        else
          render json: helpers.business_reaction_summary(chat, current_customer)
        end
      end
      format.html do
        flash[:alert] = "リアクションを保存できませんでした" if result.status.in?(%i[invalid conflict])
        redirect_to business_project_thread_path(@project, thread, anchor: "post-project_chat-#{chat.id}")
      end
    end
  end

  private

  def set_project
    @project = find_business_project!(params[:project_id])
  end
end
