require "rails_helper"

# スレッドの入力欄の下書き(端末に保存する送信前の本文・返信先)のサーバー側の合図。
# 保存・復元そのものはブラウザ側(business/chat_composer.js)で、spec/system/business/thread_drafts_spec.rb で確認する。
RSpec.describe "Business スレッドの下書き", type: :request do
  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business") }
  let(:community) { create(:community, owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画") }
  let(:thread_record) { ProjectThread.create!(project: project, customer: owner, title: "デザイン相談") }
  let(:member) { create(:customer, name: "山田メンバー", domain_name: "business") }

  before do
    [owner, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    ProjectMember.create!(project: project, customer: member)
    sign_in member
  end

  def composer
    Nokogiri::HTML(response.body).at_css("[data-thread-dock] [data-business-composer]")
  end

  def notices
    Nokogiri::HTML(response.body).css(".notifications > div").map(&:text)
  end

  def post_chat(params)
    post business_project_thread_project_chats_path(project, thread_record), params: { project_chat: params }
  end

  it "スレッドの入力欄は、会員・スレッドごとの下書きの保存先を持つ" do
    get business_project_thread_path(project, thread_record)

    expect(composer["data-draft-key"]).to eq thread_record.id.to_s
    expect(composer["data-draft-owner"]).to eq member.id.to_s
    expect(composer["data-draft-sent"]).to be_nil
    expect(composer.at_css("[data-composer-draft-notice]")["hidden"]).not_to be_nil
  end

  it "本文の送信に成功したら下書きを消す合図、スタンプなら返信先だけを外す合図を出す(1回だけ)" do
    post_chat(body: "送ります")
    follow_redirect!
    expect(composer["data-draft-sent"]).to eq "message"
    expect(notices).to eq ["送信しました"]

    get business_project_thread_path(project, thread_record)
    expect(composer["data-draft-sent"]).to be_nil

    post_chat(stamp_type: "animal_got_it")
    follow_redirect!
    expect(composer["data-draft-sent"]).to eq "stamp"
  end

  it "送信に失敗したら下書きを消す合図は出さず、復元の合図だけを出す。合図の値(true)は画面に表示しない" do
    post_chat(body: "", stamp_type: "unknown")
    follow_redirect!

    expect(composer["data-draft-sent"]).to be_nil
    expect(composer["data-restore-draft"]).to eq "true"
    expect(notices.size).to eq 1
    expect(notices.first).to include("送信できませんでした")
    expect(notices).not_to include("true")
  end

  it "お知らせ(タイムライン)・個別メッセージの入力欄には下書きの保存先を付けない(今回の対象外)" do
    get business_community_path(community)
    timeline = Nokogiri::HTML(response.body).at_css("[data-business-composer]")
    expect(timeline).to be_nil.or(satisfy { |node| node["data-draft-key"].nil? })

    sign_in owner
    post business_direct_messages_path, params: { customer_id: member.id }
    follow_redirect!
    dm = Nokogiri::HTML(response.body).at_css("[data-business-composer]")
    expect(dm).to be_present
    expect(dm["data-draft-key"]).to be_nil
    expect(dm.at_css("[data-composer-draft-notice]")).to be_nil
    expect(dm.at_css("[data-composer-reply]")).to be_nil
  end
end
