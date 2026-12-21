# プロジェクト内のスレッド。閲覧・投稿はプロジェクト参加者(管理者を含む)、作成はプロジェクトの設定
# (BusinessAccess#can_create_project_thread?)、タイトル・説明の編集は作成者か管理者、削除は管理者だけ。
# コピーして作成(copy)は、閲覧できる参加者のうち新しいスレッドを作成できる人だけ。
class Business::ProjectThreadsController < ApplicationController
  include BusinessAccessControl

  THREADS_PER_PAGE = 20

  layout "business"

  before_action :set_project
  before_action :require_business_project_participant!
  before_action :ensure_thread_creatable!, only: [:new, :create, :copy]
  before_action :link_legacy_chats, only: [:index, :show]
  before_action :set_thread, only: [:show, :edit, :update, :destroy, :copy]
  before_action :set_copy_source, only: [:create]
  before_action :ensure_thread_editable!, only: [:edit, :update]
  before_action :ensure_thread_destroyable!, only: [:destroy]

  def index
    @threads = @project.project_threads.includes(customer: { profile_image_attachment: :blob }, list_background_image_attachment: :blob)
      .display_order.page(params[:page]).per(THREADS_PER_PAGE)
    @thread_post_counts = ProjectChat.where(project_thread_id: @threads.map(&:id)).group(:project_thread_id).count
    @announcements = @project.project_announcements.includes(:project_thread, :customer).recent.limit(ProjectAnnouncement::DISPLAY_LIMIT)
  end

  def show
    @messages = @thread.project_chats
      .includes(:mentioned_customers, customer: { profile_image_attachment: :blob },
                reply_to: [:mentioned_customers, :customer, { attachments_attachments: :blob }])
      .with_attached_attachments
      .order(created_at: :asc)
    message_ids = @messages.map(&:id)
    @reaction_counts = ProjectChatReaction.where(project_chat_id: message_ids).group(:project_chat_id, :reaction_type).count
      .each_with_object(Hash.new { |hash, key| hash[key] = {} }) { |((chat_id, type), count), counts| counts[chat_id][type] = count }
    @my_reactions = ProjectChatReaction.where(project_chat_id: message_ids, customer_id: current_customer.id).pluck(:project_chat_id, :reaction_type).to_h
    @new_message = ProjectChat.new
    # 返信ボタンを JS なしで押したとき(?reply_to=ID)。同じスレッドの投稿だけを返信先にする。
    @reply_to = @messages.find { |msg| msg.id == params[:reply_to].to_i } if params[:reply_to].present?
    # 未読: 既読位置より後の、自分以外の最初の投稿の前に「ここから未読」を出す(移動と既読の更新は business/thread_unread.js)。
    # 記録が無い人(初めて開く・この機能より前からの参加者)には未読を出さない(過去の投稿を突然すべて未読にしない)。
    @last_read_chat_id = ProjectThreadRead.last_read_chat_id_for(current_customer, @thread)
    @first_unread_id = @last_read_chat_id && @messages.find { |msg| msg.id > @last_read_chat_id && msg.customer_id != current_customer.id }&.id
  end

  def new
    @thread = @project.project_threads.build
  end

  # 元の内容を入れた新規作成フォーム。保存(create)するまでスレッドも画像も作らない。
  def copy
    @source_thread = @thread
    @thread = Business::ProjectThreads::Copy.build(@source_thread)
    @copy_image = true
    render :new
  end

  def create
    @thread = @project.project_threads.build(thread_params)
    @thread.customer = current_customer

    if save_thread
      redirect_to business_project_thread_path(@project, @thread), notice: "スレッドを作成しました"
    else
      render :new
    end
  end

  def edit
  end

  def update
    if @thread.update(thread_params)
      redirect_to business_project_thread_path(@project, @thread), notice: "スレッドを更新しました"
    else
      render :edit
    end
  end

  # 未所属チャットの紐づけ(LegacyChatBackfill)と同じロックで、削除途中のスレッドへ紐づくのを防ぐ。
  def destroy
    @project.with_lock { @thread.destroy }
    redirect_to business_project_threads_path(@project), notice: "スレッドを削除しました"
  end

  private

  def set_project
    @project = find_business_project!(params[:project_id])
    @community = @project.community
  end

  # デプロイ中に旧コードが残したデータ(全体トークの無いプロジェクト・スレッド未所属の投稿)を、
  # 手動の backfill を待たずに補う。失敗したら画面で再読み込みを案内する。
  def link_legacy_chats
    @thread_repair_failed = !Business::ProjectThreads::LegacyChatBackfill.call_safely(project: @project)
  end

  # 別プロジェクトのスレッド ID を指定しても見つからない(404)ようにする。
  def set_thread
    @thread = @project.project_threads.find(params[:id])
  end

  # コピー元は ID だけ受け取り、このプロジェクトのスレッドから探す(別プロジェクトの ID は 404)。
  def set_copy_source
    @source_thread = @project.project_threads.find(params[:copy_source_id]) if params[:copy_source_id].present?
  end

  def save_thread
    return @thread.save unless @source_thread

    @copy_image = params[:copy_image] == "1"
    Business::ProjectThreads::Copy.save(thread: @thread, source: @source_thread, copy_image: @copy_image)
  end

  def ensure_thread_creatable!
    return if current_customer.can_create_project_thread?(@project)

    redirect_to business_project_threads_path(@project), alert: "このプロジェクトでスレッドを作成する権限がありません。"
  end

  def ensure_thread_editable!
    return if current_customer.can_edit_project_thread?(@thread)

    redirect_to business_project_thread_path(@project, @thread), alert: "このスレッドを編集する権限がありません。"
  end

  def ensure_thread_destroyable!
    return if current_customer.can_destroy_project_thread?(@thread)

    message = @thread.general? ? "「#{ProjectThread::DEFAULT_TITLE}」は削除できません。" : "スレッドはプロジェクトの管理者だけが削除できます。"
    redirect_to business_project_thread_path(@project, @thread), alert: message
  end

  def thread_params
    params.require(:project_thread).permit(
      :title, :description,
      :list_color, :list_icon, :list_background_image,
      :list_background_image_position_x, :list_background_image_position_y, :remove_list_background_image
    )
  end
end
