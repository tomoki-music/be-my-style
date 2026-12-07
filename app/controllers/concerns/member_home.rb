# 音楽側のログイン後ホーム(/)の本文。「① コミュニティに参加 → ② イベントに参加」の順に並べる。(/business は Business::HomesController)
module MemberHome
  extend ActiveSupport::Concern

  private

  def load_member_home
    @community_flow = Homes::MusicCommunityFlow.call(current_customer)
  end
end
