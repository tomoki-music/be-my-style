require "rails_helper"

RSpec.describe Homes::MusicCommunityFlow do
  let(:now) { Time.zone.parse("2026-12-07 12:00:00") }
  let(:music) { Domain.find_or_create_by!(name: "music") }
  let(:business) { Domain.find_or_create_by!(name: "business") }
  let(:organizer) { create(:customer) }
  let(:customer) { create(:customer) }

  def community!(name, domain: music)
    create(:community, name: name, domain: domain, owner: organizer)
  end

  def event!(community, start_at, end_at: start_at + 2.hours)
    create(:event, :event_with_songs, community: community,
      event_start_time: start_at, event_end_time: end_at, event_entry_deadline: start_at - 1.hour)
  end

  it "参加中は音楽コミュニティの参加行だけ、申請中は参加行の無い参加申請だけにする" do
    joined = community!("参加中")
    applied = community!("申請中")
    approved = community!("承認済み")
    nakama = community!("NAKAMA", domain: business)
    community!("無関係")
    [joined, approved, nakama].each { |c| CommunityCustomer.create!(community: c, customer: customer) }
    [applied, approved].each { |c| Permit.create!(community: c, customer: customer) }

    result = described_class.call(customer, now: now)

    expect(result.joined).to contain_exactly(joined, approved)
    expect(result.pending).to eq [applied]
    expect(result).to be_joined
  end

  it "未参加ならイベントを取得しない" do
    applied = community!("申請中")
    Permit.create!(community: applied, customer: customer)
    event!(applied, now + 1.day)

    result = described_class.call(customer, now: now)

    expect(result).not_to be_joined
    expect(result.events).to eq []
  end

  it "参加先が主催・共同開催する開催中・開催予定を、重複なしで開始日時・id 順に最大5件返す" do
    a = community!("A")
    b = community!("B")
    other = community!("よそ")
    [a, b].each { |c| CommunityCustomer.create!(community: c, customer: customer) }

    event!(a, now - 3.hours, end_at: now)
    ongoing = event!(a, now - 1.hour, end_at: now + 1.hour)
    cohosted = event!(a, now + 1.day)
    cohosted.event_communities.create!(community: b)
    by_other = event!(other, now + 2.days)
    by_other.event_communities.create!(community: b)
    event!(other, now + 3.hours)
    same_time = Array.new(2) { event!(b, now + 3.days) }
    event!(a, now + 10.days)

    expect(described_class.call(customer, now: now).events).to eq [ongoing, cohosted, by_other, *same_time.sort_by(&:id)]
  end

  it "運営表示はオーナー・共同オーナーだけ" do
    own = create(:community, domain: music, owner: customer)
    member = community!("参加だけ")
    [own, member].each { |c| CommunityCustomer.create!(community: c, customer: customer) }

    expect(described_class.call(customer, now: now).managed_ids).to eq Set[own.id]
  end
end
