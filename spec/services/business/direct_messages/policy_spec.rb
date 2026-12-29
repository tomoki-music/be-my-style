require "rails_helper"

# 一覧(startable_recipients)と1件ごとの判定(can_start?)が、どの組み合わせでも同じ結果になることを確かめる。
RSpec.describe Business::DirectMessages::Policy do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }

  def person(name, domain: "business", **attributes)
    create(:customer, name: name, domain_name: domain, **attributes)
  end

  def join(community, *customers)
    customers.each { |customer| CommunityCustomer.create!(community: community, customer: customer) }
  end

  it "役割・停止・退会・プロジェクト参加のすべての組み合わせで can_start? と一致する" do
    admin = person("管理者", is_owner: :admin)
    music_admin = person("音楽だけの管理者", domain: "music", is_owner: :admin)
    owner = person("オーナー")
    operator = person("運営者")
    member = person("メンバー")
    other_owner = person("別のオーナー")
    both = person("両方に参加")
    suspended = person("コミュニティ停止中")
    suspended_in_one = person("片方だけ停止中")
    music_only = person("音楽だけ", domain: "music")
    withdrawn = person("退会")
    invited = person("招待だけ")
    project_suspended = person("プロジェクト停止中")
    music_owner = person("音楽コミュニティのオーナー")
    music_member = person("音楽コミュニティの参加者")
    person("どこにも参加していない")

    community = create(:community, name: "A", owner: owner, domain: business_domain)
    other = create(:community, name: "B", owner: other_owner, domain: business_domain)
    music = create(:community, name: "M", owner: music_owner, domain: music_domain)
    CommunityOwner.create!(community: community, customer: operator)
    join(community, owner, operator, member, both, suspended, suspended_in_one, music_only, withdrawn, music_admin)
    join(other, other_owner, both, suspended_in_one)
    join(music, music_owner, music_member)
    secret = Project.create!(community: community, customer: owner, title: "招待制", visibility: :private)
    [invited, project_suspended, suspended].each { |customer| ProjectMember.create!(project: secret, customer: customer) }
    CommunityAccessSuspension.create!(community: community, customer: suspended)
    CommunityAccessSuspension.create!(community: other, customer: suspended_in_one)
    ProjectAccessSuspension.create!(project: secret, customer: project_suspended)
    withdrawn.update_columns(is_deleted: true)

    everyone = Customer.all.to_a
    everyone.each do |sender|
      expected = everyone.select { |recipient| described_class.can_start?(sender, recipient) }.map(&:name)
      expect(described_class.startable_recipients(sender).pluck(:name)).to match_array(expected), "#{sender.name} の一覧が can_start? と一致しない"
    end

    # 期待する相手そのものも、代表の役割で固定する(両方が同じ誤りになるのを防ぐ)。
    expect(described_class.startable_recipients(owner).pluck(:name))
      .to contain_exactly("運営者", "メンバー", "両方に参加", "片方だけ停止中", "招待だけ", "音楽だけの管理者")
    expect(described_class.startable_recipients(other_owner).pluck(:name)).to contain_exactly("両方に参加")
    expect(described_class.startable_recipients(member)).to be_empty
    expect(described_class.startable_recipients(music_owner)).to be_empty
    expect(described_class.startable_recipients(withdrawn)).to be_empty
    expect(described_class.startable_recipients(nil)).to be_empty
  end
end
