require "rails_helper"

RSpec.describe Chat::DirectChatStartPolicy do
  let(:recipient) { create(:customer) }

  def mutual_follow!(a, b)
    Relationship.create!(follower_id: a.id, followed_id: b.id)
    Relationship.create!(follower_id: b.id, followed_id: a.id)
  end

  def startable?(sender)
    described_class.startable?(sender: sender, recipient: recipient)
  end

  it "相互フォローなら一般会員でも始められる" do
    sender = create(:customer)
    mutual_follow!(sender, recipient)

    expect(startable?(sender)).to be true
  end

  it "片方向フォローだけでは一般会員は始められない" do
    sender = create(:customer)
    Relationship.create!(follower_id: sender.id, followed_id: recipient.id)

    expect(startable?(sender)).to be false
  end

  it "システム管理者は相互フォローなしで始められる" do
    expect(startable?(create(:customer, is_owner: :admin))).to be true
  end

  it "コミュニティのオーナー・マネージャー・一般会員には例外を適用しない" do
    %i[general community_owner manager].each do |role|
      expect(startable?(create(:customer, is_owner: role))).to be(false), "#{role} は免除されない"
    end
  end

  it "受信者が管理者でも、送信者の一般会員には例外を適用しない" do
    admin = create(:customer, is_owner: :admin)

    expect(described_class.startable?(sender: recipient, recipient: admin)).to be false
  end

  it "管理者でも退会済みの会員や自分自身とは始められない" do
    admin = create(:customer, is_owner: :admin)
    withdrawn = create(:customer, is_deleted: true)

    expect(described_class.startable?(sender: admin, recipient: withdrawn)).to be false
    expect(described_class.startable?(sender: admin, recipient: admin)).to be false
  end
end
