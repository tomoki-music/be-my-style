# app/controllers/business/project_chats_controller.rb
# スレッドへの投稿。スレッド指定の無い旧導線(/business/projects/:id/project_chats)は「全体トーク」へ送る。
class Business::ProjectChatsController < ApplicationController
  include BusinessChatSubmission
  include BusinessAccessControl

  before_action :set_project
  before_action :require_business_project_participant!
  before_action :set_thread

  def create
    attributes = business_chat_attributes(:project_chat, media_target: @thread)
    return redirect_after_business_chat_failure(business_project_thread_path(@project, @thread), business_chat_too_many_files_message) if attributes.nil?

    @chat = @project.project_chats.build(attributes)
    @chat.project_thread = @thread
    @chat.customer = current_customer
    # 返信先(同じスレッドの投稿か、存在するかはモデルで検証する)。
    @chat.reply_to_id = params.dig(:project_chat, :reply_to_id).presence

    if @chat.save
      # メンションの記録を先に作る(通知・メールの文面が「メンションされた」になるかは、この記録で決まる)。
      Business::ProjectChats::SyncMentions.call(@chat)
      Business::ProjectThreads::NotifyPost.call(@chat)
      # 送信できたことを入力欄の下書き(business/chat_composer.js)に伝える。本文の送信では下書きを消し、
      # スタンプの送信では返信先だけを外す(書きかけの本文は残す)。失敗時は何もしないので下書きは残る。
      flash[@chat.stamped? ? :business_thread_stamp_sent : :business_thread_draft_sent] = true
      # 送った投稿の位置へ戻す(入力欄は画面下部に固定しているので、ページの先頭へ戻すと流れを見失う)。
      redirect_to business_project_thread_path(@project, @thread, anchor: "post-project_chat-#{@chat.id}"), notice: "送信しました"
    else
      redirect_after_business_chat_failure(business_project_thread_path(@project, @thread), business_chat_error_message(@chat))
    end
  end

  def destroy
    chats = params[:thread_id].present? ? @thread.project_chats : @project.project_chats
    @chat = chats.find(params[:id])
    @chat.destroy if @chat.customer == current_customer
    redirect_to business_project_thread_path(@project, @chat.project_thread || @thread)
  end

  private

  def set_project
    @project = find_business_project!(params[:project_id])
  end

  # スレッド指定の無い旧導線は「全体トーク」へ(旧コードで作られたプロジェクトでも、無ければ作って送る)。
  def set_thread
    @thread = params[:thread_id].present? ? @project.project_threads.find(params[:thread_id]) : ProjectThread.general_for!(@project)
  end
end
