require "rails_helper"

# 同時操作でも「リアクションは1人1投稿1種類」「個別メッセージの会話は2人につき1件」になることを、
# アプリの検証だけでなく DB の一意制約と、制約違反時の処理(やり直し・既存行の再利用)で確かめる。
RSpec.describe "NAKAMA の一意性(リアクション・個別会話)", type: :model do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business") }
  let(:member) { create(:customer, domain_name: "business") }
  let(:community) { create(:community, owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "企画") }
  let(:chat) { ProjectChat.create!(project: project, project_thread: ProjectThread.general_for!(project), customer: owner, content_format: :plain, body: "本文") }

  describe "リアクション" do
    it "DB の一意制約で、同じ人・同じ投稿の2行目は種類が違っても保存できない(検証を通さない書き込みでも)" do
      ProjectChatReaction.new(project_chat: chat, customer: member, reaction_type: "heart").save!(validate: false)
      expect {
        ProjectChatReaction.new(project_chat: chat, customer: member, reaction_type: "tada").save!(validate: false)
      }.to raise_error(ActiveRecord::RecordNotUnique)
      expect(ProjectChatReaction.where(project_chat: chat, customer: member).count).to eq 1
    end

    it "同時に押されて保存が一意制約で弾かれても、やり直して1行のまま正しい状態になる" do
      # 別のリクエストが先に同じ人のリアクション(別の種類)を保存したが、こちらの最初の読み取りには見えなかった状態を作る。
      ProjectChatReaction.new(project_chat: chat, customer: member, reaction_type: "eyes").save!(validate: false)
      stale_read = true
      allow(ProjectChatReaction).to receive(:lock).and_wrap_original do |original, *args|
        if stale_read
          stale_read = false
          ProjectChatReaction.none
        else
          original.call(*args)
        end
      end

      result = Business::ProjectChats::ToggleReaction.call(chat: chat, customer: member, reaction_type: "heart")

      expect(result.status).to eq :changed
      expect(ProjectChatReaction.where(project_chat: chat, customer: member).pluck(:reaction_type)).to eq ["heart"]
    end
  end

  describe "個別メッセージの会話" do
    it "DB の一意制約で、同じ2人の会話の2行目は保存できない" do
      low, high = [owner.id, member.id].minmax
      BusinessDirectConversation.new(customer_low_id: low, customer_high_id: high).save!(validate: false)
      expect {
        BusinessDirectConversation.new(customer_low_id: low, customer_high_id: high).save!(validate: false)
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "どちらの側から始めても同じ1件になり、並び順が逆の行は検証で作れない" do
      first = BusinessDirectConversation.find_or_start!(owner, member)
      expect(BusinessDirectConversation.find_or_start!(member, owner)).to eq first

      low, high = [owner.id, member.id].minmax
      reversed = BusinessDirectConversation.new(customer_low_id: high, customer_high_id: low)
      expect(reversed).not_to be_valid
      expect(BusinessDirectConversation.count).to eq 1
    end

    it "同時に始めて一意制約で弾かれた側は、先に作られた会話を使う" do
      allow(BusinessDirectConversation).to receive(:between).and_return(nil)
      low, high = [owner.id, member.id].minmax
      existing = BusinessDirectConversation.create!(customer_low_id: low, customer_high_id: high, started_by: owner)

      expect(BusinessDirectConversation.find_or_start!(member, owner)).to eq existing
      expect(BusinessDirectConversation.count).to eq 1
    end
  end
end
