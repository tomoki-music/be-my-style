class Business::CommunitiesController < ApplicationController
  include BusinessAccessControl

  layout "business"

  before_action :set_community, only: [:show, :edit, :update, :destroy, :destroy_confirmation, :destroy_blocked, :permits]
  before_action -> { require_business_eligibility!(business_community_path(@community), manager: current_customer.can_manage_community?(@community)) }, only: [:show]
  before_action :ensure_community_manager!, only: [:edit, :update, :permits]
  before_action :ensure_community_owner!, only: [:destroy, :destroy_confirmation, :destroy_blocked]
  before_action :load_pending_permit_count, only: [:edit, :update]
  before_action only: [:new, :create] do
    require_feature!(:business_community_create, redirect_to_path: business_communities_path)
  end

  # ホームの「参加中のコミュニティ」から開く一覧。ログイン中の本人が参加済みのコミュニティだけを出す(未参加はホームで探す)。
  # 各カードに参加状況と人数を出す。どちらも表示中のページ分だけをまとめて求める。
  def index
    directory = Business::CommunityDirectory.joined(current_customer, page: params[:page], per: 5)
    @communities = directory.communities
    @join_statuses = directory.statuses
    @member_counts = CommunityCustomer.where(community_id: @communities.map(&:id))
      .joins(:customer).merge(Customer.active).group(:community_id).count
  end

  # 未参加者には参加申請に必要な名称・紹介だけを見せ、プロジェクト・タイムライン・メンバーは参加者(運営者を含む)に限る。
  # 運営者にも参加者と同じ画面を出し、承認・停止・設定変更はメンバー管理 / 編集画面へ分ける。
  def show
    # 招待先のプロジェクトの親コミュニティへの参加を待っていた人が、承認後にこの画面を開いたら(承認メールのリンクなど)、プロジェクトへ進める。
    invitation_path = Business::SignupInvitations::Resume.call(current_customer, community: @community)
    return redirect_to(invitation_path, notice: "コミュニティに参加できたため、招待されたプロジェクトへご案内しました。") if invitation_path

    @can_view_internal = current_customer.business_community_participant?(@community)
    @join_status = Business::Memberships::CommunityStatuses.for(customer: current_customer, community: @community)

    @can_manage = current_customer.can_manage_community?(@community)
    @can_create_project = current_customer.can_create_project_for?(@community)
    load_pending_permit_count if @can_manage
    return unless @can_view_internal

    # 限定公開は一覧に出さず、プライベートは本人が参加済みのものだけ出す(どちらも管理メニューの「プロジェクト管理」には出す)。
    @projects = @community.projects.listed_for(current_customer).with_attached_project_image.with_attached_list_background_image.recently_updated.to_a
    @project_statuses = Business::Memberships::ProjectStatuses.call(customer: current_customer, projects: @projects)
    @timeline_posts = @community.community_posts.includes(customer: { profile_image_attachment: :blob }).with_attached_attachments.order(created_at: :desc)
  end

  def new
    @community = Community.new
  end

  def create
    @community = Community.new(community_params)
    @community.owner = current_customer
    @community.domain_id = @current_domain.id
    @community.required_plan_for_event_creation = "premium"

    begin
      ActiveRecord::Base.transaction do
        @community.save!
        Rails.logger.error "✅ community saved: #{@community.id}"

        CommunityCustomer.create!(
          community_id: @community.id,
          customer_id: current_customer.id
        )
        Rails.logger.error "✅ community_customer created"
      end

      redirect_to business_community_path(@community)

    rescue => e
      Rails.logger.error "🔥🔥🔥 ERROR 🔥🔥🔥"
      Rails.logger.error e.class.name
      Rails.logger.error e.message
      Rails.logger.error e.backtrace.join("\n")
      Rails.logger.error "🔥🔥🔥 END 🔥🔥🔥"

      render :new
    end
  end

  def edit
  end

  def update
    if @community.update(community_params)
      redirect_to business_community_path(@community), notice: "更新しました"
    else
      render :edit
    end
  end

  # 削除前の確認画面。削除の可否(共催イベントの主催)は destroy と同じモデルの判定に任せ、ここでは止まると分かれば先に案内する。
  def destroy_confirmation
    return redirect_to(destroy_blocked_business_community_path(@community)) if @community.primary_cohosted_events.exists?

    @deletion_impact = Business::CommunityDeletionImpact.call(@community)
  end

  def destroy
    if @community.destroy
      redirect_to business_communities_path, notice: "コミュニティ「#{@community.name}」を削除しました。"
    else
      redirect_to destroy_blocked_business_community_path(@community)
    end
  end

  # 削除を止めた理由と対象イベント。トーストでは読み切れないため、消えないページで案内する。
  def destroy_blocked
    @blocked_events = @community.primary_cohosted_events.order(:id).page(params[:page]).per(Community::BLOCKED_EVENTS_PER_PAGE)
    return if @blocked_events.total_count.positive?

    redirect_to business_community_path(@community), notice: "削除を止めている共催イベントはありません。"
  end

  # メンバー管理: 参加申請の承認・却下、参加者のアクセス停止・解除。
  def permits
    @permits = pending_permits
    @members = @community.active_customers.includes(profile_image_attachment: :blob).order("community_customers.created_at")
    @suspensions = @community.community_access_suspensions.includes(customer: { profile_image_attachment: :blob }).order(:created_at)
    # 停止ボタンを出さない運営者(can_manage_community? と同じ範囲)を1回の問い合わせで求める。
    @manager_ids = (@community.community_owners.pluck(:customer_id) + [@community.owner_id]).compact.to_set
  end

  private

  def load_pending_permit_count
    @pending_permit_count = pending_permits.count
  end

  def pending_permits
    @community.permits.joins(:customer).merge(Customer.active).includes(:customer).order(:created_at)
  end

  def set_community
    @community = find_business_community!(params[:id])
  end

  # 通常画面の管理メニューと同じ条件(オーナー / 管理権限 / 管理者)。
  def ensure_community_manager!
    return if current_customer.can_manage_community?(@community)

    redirect_to business_community_path(@community), alert: "このコミュニティを編集する権限がありません。"
  end

  # 編集画面の削除ボタンの表示と同じ判定(Customer#can_destroy_community?)。
  def ensure_community_owner!
    return if current_customer.can_destroy_community?(@community)

    redirect_to business_community_path(@community), alert: "このコミュニティを削除する権限がありません。"
  end

  def community_params
    permitted = params.require(:community).permit(
      :name,
      :introduction,
      :prefecture_id,
      :community_image,
      :community_image_position_x,
      :community_image_position_y,
      :activity_stance,
      :join_approval_mode,
      :list_color,
      :list_icon,
      :list_background_image,
      :list_background_image_position_x,
      :list_background_image_position_y,
      :remove_list_background_image,
      :member_share_link_enabled
    )
    # 招待用URLのメンバーへの表示は、編集画面からシステム管理者・オーナー本人だけが変えられる(運営者は変えられない)。
    permitted.delete(:member_share_link_enabled) unless action_name == "update" && current_customer.can_change_business_member_share_link?(@community)
    permitted
  end

end
