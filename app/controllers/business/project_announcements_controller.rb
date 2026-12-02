# スレッドへのリンク付きの案内。作成・取消はシステム管理者と親コミュニティのオーナー本人だけ
# (BusinessAccess#can_announce_project_thread?。スレッドの固定と同じ条件)。案内先は同じプロジェクトのスレッドに限る。
class Business::ProjectAnnouncementsController < ApplicationController
  include BusinessAccessControl

  # 二重送信(連打・再送)で同じ案内と通知を重ねて作らないための間隔。
  DUPLICATE_WINDOW = 1.minute

  layout "business"

  before_action :set_project
  before_action :require_business_project_participant!
  before_action :ensure_announceable!

  def new
    thread = @project.project_threads.find_by(id: params[:thread_id]) || ProjectThread.default_for(@project)
    @announcement = @project.project_announcements.build(project_thread: thread)
    load_threads
  end

  def create
    @announcement = @project.project_announcements.build(
      project_thread: @project.project_threads.find_by(id: announcement_params[:project_thread_id]),
      message: announcement_params[:message].to_s.strip.presence,
      customer: current_customer
    )

    if (duplicate = recent_duplicate)
      return redirect_to business_project_thread_path(@project, duplicate.project_thread_id), notice: "このスレッドは案内済みです"
    end

    if @announcement.save
      recipients = Business::ProjectAnnouncements::Notify.call(@announcement)
      redirect_to business_project_thread_path(@project, @announcement.project_thread),
        notice: "スレッドを案内しました（#{recipients.size}人に通知）"
    else
      load_threads
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    @project.project_announcements.find(params[:id]).destroy
    redirect_to business_project_path(@project), notice: "案内を取り消しました"
  end

  private

  def set_project
    @project = find_business_project!(params[:project_id])
    @community = @project.community
  end

  def ensure_announceable!
    return if current_customer.can_announce_project_thread?(@project)

    redirect_to business_project_path(@project), alert: "スレッドを案内できるのは、システム管理者とコミュニティのオーナーだけです。"
  end

  def load_threads
    @threads = @project.project_threads.display_order.to_a
  end

  def recent_duplicate
    return nil if @announcement.project_thread.nil?

    @project.project_announcements.where(customer: current_customer, project_thread: @announcement.project_thread, message: @announcement.message)
      .where("created_at > ?", DUPLICATE_WINDOW.ago).first
  end

  def announcement_params
    params.fetch(:project_announcement, {}).permit(:project_thread_id, :message)
  end
end
