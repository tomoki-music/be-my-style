class Business::CommunityPostsController < ApplicationController
  include BusinessChatSubmission

  before_action :set_community
  before_action :ensure_participant!
  before_action :ensure_announcement_poster!
  before_action only: [:create] do
    require_feature!(:business_community_post_create, community: @community, redirect_to_path: business_community_path(@community))
  end

  def create
    # お知らせではスタンプを新しく送れない(過去のスタンプ投稿は表示したまま残す)。
    if params.dig(:community_post, :stamp_type).present?
      return redirect_to business_community_path(@community, anchor: "timeline"), alert: "お知らせではスタンプは送れません。"
    end

    attributes = business_chat_attributes(:community_post, media_target: @community)
    return redirect_after_business_chat_failure(business_community_path(@community), business_chat_too_many_files_message) if attributes.nil?

    post = CommunityPost.new(attributes)
    post.customer = current_customer
    post.community = @community

    if post.save
      redirect_to business_community_path(@community, anchor: "timeline"), notice: "お知らせを投稿しました"
    else
      redirect_after_business_chat_failure(business_community_path(@community), business_chat_error_message(post))
    end
  end

  private

  def set_community
    @community = Community.find_by!(
      id: params[:community_id],
      domain_id: @current_domain.id
    )
  end

  def ensure_participant!
    return if current_customer.business_community_participant?(@community)

    redirect_to business_community_path(@community), alert: "コミュニティに参加すると投稿できます。"
  end

  # お知らせの投稿はシステム管理者・オーナー・運営者だけ(BusinessAccess#can_post_community_announcement?)。
  def ensure_announcement_poster!
    return if current_customer.can_post_community_announcement?(@community)

    redirect_to business_community_path(@community, anchor: "timeline"), alert: "お知らせを投稿できるのは、コミュニティのオーナー・運営者です。"
  end
end
