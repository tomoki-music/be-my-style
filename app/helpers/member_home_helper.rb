# ログイン後ホームのカード表示。状態は Homes::MyCommunities / Homes::MyProjects が返す記号に対応する。
# 音楽側のホーム(/)は Homes::MusicCommunityFlow で音楽コミュニティだけを扱い、Business への導線は置かない。
module MemberHomeHelper
  COMMUNITY_STATUS_LABELS = {
    manager: "運営",
    member: "参加中",
    pending: "承認待ち"
  }.freeze

  PROJECT_STATUS_LABELS = {
    manager: "管理",
    owner: "主催",
    member: "参加中",
    pending: "承認待ち"
  }.freeze

  def member_home_community_status_label(status)
    COMMUNITY_STATUS_LABELS.fetch(status)
  end

  def member_home_project_status_label(status)
    PROJECT_STATUS_LABELS.fetch(status)
  end

  def member_home_project_search_available?
    current_customer.admin? || current_customer.business_user?
  end
end
