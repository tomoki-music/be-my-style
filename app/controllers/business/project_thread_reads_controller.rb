# スレッドの既読位置(ProjectThreadRead)を進める。画面に表示された投稿に応じて business/thread_unread.js が送る。
# 進められるのは自分の記録だけ(会員は送らせず current_customer に固定)で、スレッドを閲覧できるプロジェクトの参加者に限る
# (プライベートは find_business_project! で非参加者に 404、ほかは require_business_project_participant! で戻す)。
# スレッドは同じプロジェクトのもの、投稿はそのスレッドのものだけを受け付ける。
class Business::ProjectThreadReadsController < ApplicationController
  include BusinessAccessControl

  before_action :set_project
  before_action :require_business_project_participant!

  def update
    thread = @project.project_threads.find(params[:thread_id])
    chat = thread.project_chats.find_by(id: params[:last_read_chat_id].to_s[/\A\d+\z/])
    return head(:unprocessable_entity) unless chat

    read = ProjectThreadRead.advance!(customer: current_customer, thread: thread, chat_id: chat.id)
    render json: { last_read_chat_id: read.last_read_chat_id }
  end

  private

  def set_project
    @project = find_business_project!(params[:project_id])
    @community = @project.community
  end
end
