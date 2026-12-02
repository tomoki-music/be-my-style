require "rails_helper"

RSpec.describe "Business::CommunityPosts", type: :request do
  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business") }
  let(:community) { create(:community, owner: owner, domain: business_domain) }
  let(:free_member) { create(:customer, domain_name: "business") }

  before do
    CommunityCustomer.find_or_create_by!(customer: owner, community: community)
    CommunityCustomer.find_or_create_by!(customer: free_member, community: community)
  end

  def post_to(target, body)
    post business_community_community_posts_path(target), params: { community_post: { body: body } }
  end

  # コミュニティの投稿は「お知らせ」。投稿はシステム管理者・オーナー・運営者だけで、一般メンバーは閲覧のみ。
  context "一般メンバー(Free プラン・お試し OFF)" do
    before { sign_in free_member }

    it "お知らせを閲覧でき、投稿はできない(投稿フォームもスタンプも出さない)" do
      CommunityPost.create!(community: community, customer: owner, body: "オーナーのお知らせです")

      get business_community_path(community)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("#community-timeline-title").text).to eq "お知らせ"
      expect(response.body).to include("オーナーのお知らせです", "投稿できるのは、コミュニティのオーナー・運営者です。")
      expect(page.at_css("#timeline form")).to be_nil
      expect(page.at_css("#timeline .business-stamp-picker")).to be_nil
      expect(response.body).not_to include("lightプラン以上で開放")

      expect { post_to(community, "はじめまして") }.not_to change(CommunityPost, :count)
      expect(flash[:alert]).to eq "お知らせを投稿できるのは、コミュニティのオーナー・運営者です。"
    end
  end

  context "投稿できる人" do
    let(:operator) { create(:customer, domain_name: "business") }
    let(:admin) { create(:customer, domain_name: "business", is_owner: :admin) }

    before do
      CommunityOwner.find_or_create_by!(community: community, customer: operator)
    end

    it "オーナー本人(Free プラン)は投稿フォームから投稿でき、スタンプのピッカーは出ない" do
      expect(owner.plan).to eq "free"
      sign_in owner
      get business_community_path(community)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("#timeline form.business-chat-form")).to be_present
      expect(page.at_css("#timeline .business-stamp-picker")).to be_nil
      expect(response.body).to include("参加者へのお知らせを書く...")

      expect { post_to(community, "来週の集まりのお知らせ") }.to change(CommunityPost, :count).by(1)
      expect(response).to redirect_to(business_community_path(community, anchor: "timeline"))
    end

    it "運営者(コミュニティの編集権限)とシステム管理者も投稿できる" do
      sign_in operator
      expect { post_to(community, "運営者から") }.to change(CommunityPost, :count).by(1)

      sign_in admin
      expect { post_to(community, "システム管理者から") }.to change(CommunityPost, :count).by(1)
    end

    it "新しいスタンプは送れず、過去のスタンプ投稿は表示したまま残す" do
      CommunityPost.create!(community: community, customer: free_member, stamp_type: "thanks")
      sign_in owner

      expect {
        post business_community_community_posts_path(community), params: { community_post: { stamp_type: "thanks" } }
      }.not_to change(CommunityPost, :count)
      expect(flash[:alert]).to eq "お知らせではスタンプは送れません。"

      get business_community_path(community)
      expect(Nokogiri::HTML(response.body).css("#timeline .business-chat-stamp img.stamp-illustration").size).to eq 1
    end
  end

  context "非参加者" do
    let(:outsider) { create(:customer, domain_name: "business") }

    before { sign_in outsider }

    it "Free でも有料プランでも投稿できない" do
      expect { post_to(community, "割り込み") }.not_to change(CommunityPost, :count)

      create(:subscription, customer: outsider, plan: "premium")
      expect { post_to(community, "割り込み") }.not_to change(CommunityPost, :count)
      expect(flash[:alert]).to eq "コミュニティに参加すると投稿できます。"
    end

    it "投稿フォームも本文も表示されず、参加案内が表示される" do
      CommunityPost.create!(community: community, customer: owner, body: "参加者だけが読める投稿")

      get business_community_path(community)

      expect(response.body).not_to include("参加者だけが読める投稿")
      expect(response.body).not_to include("投稿する...")
      expect(response.body).not_to include("business-stamp-picker")
      expect(response.body).to include("コミュニティの参加者のみ閲覧できます")
    end
  end

  context "他のコミュニティの参加者" do
    let(:other_community) { create(:community, owner: owner, domain: business_domain) }
    let(:other_member) { create(:customer, domain_name: "business") }

    before do
      CommunityCustomer.find_or_create_by!(customer: other_member, community: other_community)
      sign_in other_member
    end

    it "参加していないコミュニティには投稿できない" do
      expect { post_to(community, "越境投稿") }.not_to change(CommunityPost, :count)
    end
  end

  context "Business 以外のドメインのコミュニティ" do
    let(:music_community) { create(:community, owner: owner) }

    before do
      CommunityCustomer.find_or_create_by!(customer: free_member, community: music_community)
      sign_in free_member
    end

    it "Business 画面からは投稿できない" do
      expect {
        expect { post_to(music_community, "music へ") }.to raise_error(ActiveRecord::RecordNotFound)
      }.not_to change(CommunityPost, :count)
    end
  end
end
