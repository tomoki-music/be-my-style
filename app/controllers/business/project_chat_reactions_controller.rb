# スレッド投稿へのリアクション。付け外しも、誰が付けたかの一覧も、スレッドを閲覧できるプロジェクトの参加者だけ
# (プライベートは find_business_project! で非参加者に 404、ほかは require_business_project_participant! で戻す)。
class Business::ProjectChatReactionsController < ApplicationController
  include BusinessAccessControl

  layout "business"

  before_action :set_project
  before_action :require_business_project_participant!

  # 誰がどのリアクションを付けたか(種類ごと)。ダイアログ用(XHR)は一覧部分だけ、それ以外は1画面として返す。
  def show
    @thread = @project.project_threads.find(params[:thread_id])
    @chat = @thread.project_chats.find(params[:project_chat_id])
    reactions = @chat.reactions.includes(customer: { profile_image_attachment: :blob }).order(:created_at, :id).to_a
    @reaction_groups = ProjectChatReaction::TYPES.filter_map do |type, info|
      customers = reactions.select { |reaction| reaction.reaction_type == type }.map(&:customer)
      { type: type, emoji: info[:emoji], label: info[:label], customers: customers } if customers.any?
    end
    response.headers["Cache-Control"] = "no-store"
    render partial: "business/project_chat_reactions/list" if request.xhr?
  end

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
    @community = @project.community
  end
end
