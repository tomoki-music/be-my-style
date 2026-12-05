require "rails_helper"

# NAKAMA のスレッドの既読位置(どの投稿まで読んだか)。「ここから未読」の区切りの出し方と、既読位置を進める窓口の検証。
# 画面での移動・表示した範囲に応じた更新は spec/system/business/thread_unread_spec.rb で確認する。データはすべて架空。
RSpec.describe "Business スレッドの既読位置", type: :request do
  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business") }
  let(:community) { create(:community, owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画") }
  let(:thread_record) { ProjectThread.create!(project: project, customer: owner, title: "デザイン相談") }
  let(:other_thread) { ProjectThread.create!(project: project, customer: owner, title: "日程調整") }
  let(:me) { create(:customer, name: "わたし", domain_name: "business") }
  let(:member) { create(:customer, name: "山田メンバー", domain_name: "business") }

  def join_project(customer)
    CommunityCustomer.find_or_create_by!(community: community, customer: customer)
    ProjectMember.find_or_create_by!(project: project, customer: customer)
  end

  def chat(customer, body, target = thread_record)
    ProjectChat.create!(project: project, project_thread: target, customer: customer, content_format: :plain, body: body)
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def bubbles_and_divider
    page.css(".ba-bubbles > li").map do |li|
      li["data-unread-divider"] ? :divider : li.at_css(".ba-bubble")["id"].delete_prefix("post-project_chat-").to_i
    end
  end

  def mark_read(chat_id, target = thread_record, extra = {})
    patch business_project_thread_read_path(project, target), params: { last_read_chat_id: chat_id }.merge(extra), as: :json
  end

  def read_position(customer = me, target = thread_record)
    ProjectThreadRead.last_read_chat_id_for(customer, target)
  end

  before do
    CommunityCustomer.find_or_create_by!(community: community, customer: owner)
    [me, member].each { |customer| join_project(customer) }
  end

  describe "「ここから未読」の区切り" do
    let!(:first) { chat(member, "1件目") }
    let!(:mine) { chat(me, "自分の投稿") }
    let!(:second) { chat(member, "2件目") }
    let!(:third) { chat(owner, "3件目") }

    before { sign_in me }

    it "既読の記録が無い(初めて開く・この機能より前からの参加者)ときは区切りを出さず、未読にしない" do
      get business_project_thread_path(project, thread_record)

      expect(bubbles_and_divider).to eq [first.id, mine.id, second.id, third.id]
      list = page.at_css("[data-thread-unread]")
      expect(list["data-last-read-id"]).to be_nil
      expect(list["data-read-url"]).to eq business_project_thread_read_path(project, thread_record)
      # 開いただけでは記録を作らない(表示されたときにブラウザから始点を送る)。
      expect(ProjectThreadRead.count).to eq 0
    end

    it "既読位置より後の、自分以外の最初の投稿の前に区切りを出す(自分の投稿は未読にしない)" do
      ProjectThreadRead.create!(customer: me, project_thread: thread_record, last_read_chat_id: first.id)
      get business_project_thread_path(project, thread_record)

      expect(bubbles_and_divider).to eq [first.id, mine.id, :divider, second.id, third.id]
      expect(page.at_css("[data-unread-divider]").text.strip).to eq "ここから未読"
      expect(page.at_css("[data-thread-unread]")["data-last-read-id"]).to eq first.id.to_s
    end

    it "最新まで読んでいれば区切りを出さない。開いただけでは既読位置を変えない" do
      ProjectThreadRead.create!(customer: me, project_thread: thread_record, last_read_chat_id: third.id)
      get business_project_thread_path(project, thread_record)
      expect(bubbles_and_divider).not_to include(:divider)

      ProjectThreadRead.find_by(customer: me).update!(last_read_chat_id: first.id)
      get business_project_thread_path(project, thread_record)
      expect(read_position).to eq first.id
    end

    it "既読位置は会員・スレッドごとに分かれる" do
      ProjectThreadRead.create!(customer: member, project_thread: thread_record, last_read_chat_id: first.id)
      ProjectThreadRead.create!(customer: me, project_thread: other_thread, last_read_chat_id: 0)
      get business_project_thread_path(project, thread_record)

      expect(bubbles_and_divider).not_to include(:divider)
    end
  end

  describe "既読位置を進める" do
    let!(:first) { chat(member, "1件目") }
    let!(:second) { chat(member, "2件目") }
    let!(:third) { chat(member, "3件目") }

    before { sign_in me }

    it "このスレッドの投稿まで進め、前の位置へは戻さない" do
      mark_read(second.id)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("last_read_chat_id" => second.id)
      expect(read_position).to eq second.id

      mark_read(first.id)
      expect(response.parsed_body).to eq("last_read_chat_id" => second.id)
      expect(read_position).to eq second.id

      mark_read(third.id)
      expect(read_position).to eq third.id
      expect(ProjectThreadRead.where(customer: me).count).to eq 1
    end

    it "別のスレッド・存在しない・数字でない投稿は受け付けず、位置を変えない" do
      mark_read(first.id)
      elsewhere = chat(member, "別スレッドの投稿", other_thread)

      [elsewhere.id, 0, 999_999, "abc", "#{third.id}x", nil].each do |value|
        mark_read(value)
        expect(response).to have_http_status(:unprocessable_entity)
      end
      expect(read_position).to eq first.id
      expect(read_position(me, other_thread)).to be_nil
    end

    it "別の会員の既読位置は変えられない(会員を指定しても自分の記録だけが進む)" do
      ProjectThreadRead.create!(customer: member, project_thread: thread_record, last_read_chat_id: first.id)
      mark_read(third.id, thread_record, customer_id: member.id)

      expect(read_position(member)).to eq first.id
      expect(read_position(me)).to eq third.id
    end

    it "別のプロジェクトのスレッドとして送ると見つからない(本番では 404)" do
      other_project = Project.create!(community: community, customer: owner, title: "別プロジェクト")
      foreign_thread = ProjectThread.create!(project: other_project, customer: owner, title: "別の話題")
      foreign_chat = ProjectChat.create!(project: other_project, project_thread: foreign_thread, customer: owner, content_format: :plain, body: "x")

      expect {
        patch business_project_thread_read_path(project, foreign_thread), params: { last_read_chat_id: foreign_chat.id }, as: :json
      }.to raise_error(ActiveRecord::RecordNotFound)
      expect(ProjectThreadRead.count).to eq 0
    end

    it "投稿しても既読位置は変わらない(自分の投稿で、その前の他人の未読まで既読にしない)" do
      mark_read(first.id)
      post business_project_thread_project_chats_path(project, thread_record), params: { project_chat: { body: "返事します" } }

      expect(ProjectChat.order(:id).last.customer).to eq me
      expect(read_position).to eq first.id
    end

    it "ログインしていなければ記録しない" do
      sign_out me
      mark_read(first.id)

      expect(response).to have_http_status(:unauthorized).or have_http_status(:found)
      expect(ProjectThreadRead.count).to eq 0
    end
  end

  describe "閲覧できない人" do
    let!(:first) { chat(member, "1件目") }
    let(:outsider) { create(:customer, name: "部外者", domain_name: "business") }

    it "プロジェクトの参加者でなければ記録しない" do
      CommunityCustomer.find_or_create_by!(community: community, customer: outsider)
      sign_in outsider
      mark_read(first.id)

      expect(response).to have_http_status(:found)
      expect(ProjectThreadRead.count).to eq 0
    end

    it "参加を停止された人は記録できない" do
      Business::Memberships::RevokeProjectAccess.call(project: project, customer: me, suspend: true, actor: owner)
      sign_in me
      mark_read(first.id)

      expect(response).to have_http_status(:found)
      expect(ProjectThreadRead.count).to eq 0
    end

    it "プライベートのプロジェクトは、参加者でなければ見つからない(本番では 404)" do
      project.update!(visibility: :private)
      CommunityCustomer.find_or_create_by!(community: community, customer: outsider)
      sign_in outsider

      expect { mark_read(first.id) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(ProjectThreadRead.count).to eq 0
    end
  end

  it "スレッドを削除すると、そのスレッドの既読位置も消える" do
    first = chat(member, "1件目")
    ProjectThreadRead.create!(customer: me, project_thread: thread_record, last_read_chat_id: first.id)
    ProjectThreadRead.create!(customer: me, project_thread: other_thread, last_read_chat_id: first.id)

    thread_record.destroy!
    expect(ProjectThreadRead.where(customer: me).pluck(:project_thread_id)).to eq [other_thread.id]
  end
end
