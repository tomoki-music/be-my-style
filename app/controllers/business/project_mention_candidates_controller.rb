# スレッド投稿の @メンション候補。候補は、投稿時にメンションとして記録できる人(スレッド投稿の通知先と同じ参加者)と同じにする
# (Business::ProjectChats::SyncMentions)。参加者以外には候補を返さない(プライベートプロジェクトのメンバーを含む)。
# 先頭に @ALL(参加者全員)を出す。
class Business::ProjectMentionCandidatesController < ApplicationController
  include BusinessAccessControl

  MAX_RESULTS = Chat::MentionCandidates::MAX_RESULTS
  MAX_QUERY_LENGTH = Chat::MentionCandidates::MAX_QUERY_LENGTH

  before_action :set_project

  def index
    return render(json: [], status: :forbidden) unless current_customer.business_project_participant?(@project)

    query = normalize(params[:q].to_s.strip.first(MAX_QUERY_LENGTH))
    candidates = @project.thread_post_notification_recipients(except: current_customer)
    candidates = candidates.select { |customer| normalize(customer.name).include?(query) } if query.present?
    candidates = candidates.sort_by { |customer| customer.name.to_s }.first(MAX_RESULTS)
    items = candidates.map { |customer| candidate_json(customer) }
    items.unshift(all_candidate_json) if all_candidate_matches?(query)
    render json: items
  end

  private

  # 大文字・小文字と全角・半角の英数字を区別しない(日本語入力のまま打った「ａｌｌ」でも探せるようにする)。
  def normalize(text)
    text.to_s.unicode_normalize(:nfkc).downcase
  end

  def set_project
    @project = find_business_project!(params[:id])
  end

  # @ALL(参加者全員)。投稿時に、その時点の参加者全員をメンションとして記録する(Business::ProjectChats::SyncMentions)。
  # 候補を出すのは、この一覧を取得できる人(= スレッドへ投稿できる参加者)だけ。
  ALL_KEYWORDS = %w[all 全員 ぜんいん みんな].freeze

  def all_candidate_matches?(query)
    query.blank? || ALL_KEYWORDS.any? { |keyword| keyword.start_with?(query) }
  end

  def all_candidate_json
    {
      id: "all",
      name: "ALL",
      display_name: "ALL（参加者全員）",
      avatar_url: helpers.asset_path("business/nakama-app-icon-192.png")
    }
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
