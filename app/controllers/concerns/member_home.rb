# ログイン後ホーム(/)の本文。「自分のコミュニティ」と「開催予定のイベント」の2つの一覧にする。(/business は Business::HomesController)
module MemberHome
  extend ActiveSupport::Concern

  private

  def load_member_home(with_images: false)
    @my_communities = Homes::MyCommunities.call(current_customer, page: params[:community_page], with_images: with_images)
    @upcoming_events = Homes::UpcomingEvents.call
  end
end
