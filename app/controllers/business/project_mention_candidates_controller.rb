# スレッド投稿の @メンション候補。候補は、投稿時にメンションとして記録できる人(スレッド投稿の通知先と同じ参加者)と同じにする
# (Business::ProjectChats::SyncMentions)。参加者以外には候補を返さない(プライベートプロジェクトのメンバーを含む)。
class Business::ProjectMentionCandidatesController < ApplicationController
  include BusinessAccessControl

  MAX_RESULTS = Chat::MentionCandidates::MAX_RESULTS
  MAX_QUERY_LENGTH = Chat::MentionCandidates::MAX_QUERY_LENGTH

  before_action :set_project

  def index
    return render(json: [], status: :forbidden) unless current_customer.business_project_participant?(@project)

    query = params[:q].to_s.strip.first(MAX_QUERY_LENGTH).downcase
    candidates = @project.thread_post_notification_recipients(except: current_customer)
    candidates = candidates.select { |customer| customer.name.to_s.downcase.include?(query) } if query.present?
    candidates = candidates.sort_by { |customer| customer.name.to_s }.first(MAX_RESULTS)
    render json: candidates.map { |customer| candidate_json(customer) }
  end

  private

  def set_project
    @project = find_business_project!(params[:id])
  end

  def candidate_json(customer)
    {
      id: customer.id,
      name: customer.name,
      avatar_url: customer.profile_image.attached? ? rails_blob_path(customer.profile_image, only_path: true) : helpers.asset_path("no_image.jpg"),
      avatar_position: customer.profile_image_object_position
    }
  end
end
