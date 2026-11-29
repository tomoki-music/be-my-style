require "rails_helper"

RSpec.describe "チャットページの「メンバーからチャットを始める」欄", type: :request do
  # ID=1 の会員だけがプロフィール閲覧制限を免除されるため、ID=1 以外の管理者で確認する。
  let!(:first_customer) { create(:customer, name: "最初の会員") }
  let(:admin_customer) { create(:customer, name: "運営管理者", is_owner: :admin) }
  let!(:general_customer) { create(:customer, name: "一般会員さん") }
  # 管理者とも一般会員とも、共通コミュニティ・フォロー関係のない相手。
  let!(:stranger) { create(:customer, name: "見知らぬメンバー", email: "stranger-secret@example.com") }
  let!(:withdrawn) { create(:customer, name: "退会したメンバー", is_deleted: true) }
  let!(:business_only) { create(:customer, name: "ビジネスだけの会員", domain_name: "business") }

  def section_names(body)
    Nokogiri::HTML(body).css("#member-directory .admin-member-directory__item .admin-member-directory__name").map { |n| n.text.strip }
  end

  def action_label(body, customer)
    Nokogiri::HTML(body).at_css("#member-directory [data-customer-id='#{customer.id}'] .admin-member-directory__action")&.text&.strip
  end

  context "ID=1以外のシステム管理者" do
    before do
      expect(admin_customer.id).not_to eq 1
      sign_in admin_customer
    end

    it "既存の会話一覧に続いて、共通コミュニティのない相手を含む全メンバーを表示する(自分・退会済み・音楽以外は除外、メールは出さない)" do
      expect do
        get public_matchings_path
      end.not_to change(ChatRoom, :count)

      expect(response).to have_http_status(:ok)
      body = response.body
      expect(body.index("個別チャット")).to be < body.index("メンバーからチャットを始める")
      names = section_names(body)
      expect(names).to include("見知らぬメンバー", "最初の会員", "一般会員さん")
      expect(names).not_to include("運営管理者", "退会したメンバー", "ビジネスだけの会員")
      expect(body).not_to include("stranger-secret@example.com")
      expect(action_label(body, stranger)).to eq "チャットを始める"
    end

    it "表示名で検索できる" do
      get public_matchings_path(member_q: "見知らぬ")

      expect(section_names(response.body)).to eq ["見知らぬメンバー"]
    end

    it "一度に全件を読み込まず、ページ送りで最後のメンバーまで見られる" do
      per_page = Chat::AdminMemberDirectory::PER_PAGE
      last_name = format("ページ送り%03d", per_page + 1)
      (1..per_page + 1).each { |n| create(:customer, name: format("ページ送り%03d", n)) }

      get public_matchings_path(member_q: "ページ送り")
      expect(section_names(response.body).size).to eq per_page
      expect(section_names(response.body)).not_to include(last_name)
      expect(response.body).to include("member_page=2")

      get public_matchings_path(member_q: "ページ送り", member_page: 2)
      expect(section_names(response.body)).to eq [last_name]
    end

    it "一覧表示・検索では会話もメッセージも作らず、初めての相手との会話は「チャットを始める」の操作で1つだけ作られる" do
      expect do
        get public_matchings_path
        get public_matchings_path(member_q: "見知らぬ")
      end.to change(ChatRoom, :count).by(0).and change(ChatMessage, :count).by(0)

      expect do
        post public_chat_rooms_path(customer_id: stranger.id)
      end.to change(ChatRoom, :count).by(1).and change(ChatMessage, :count).by(0)
      room = ChatRoom.last
      expect(room.chat_room_customers.where(community_id: nil).pluck(:customer_id)).to contain_exactly(admin_customer.id, stranger.id)
      expect(response).to redirect_to(public_chat_room_path(room, customer_id: stranger.id))
    end

    it "既存の会話がある相手は「チャットを開く」になり、ボタン操作で会話を重複させず本文も送らない" do
      post public_chat_rooms_path(customer_id: stranger.id)
      room = ChatRoom.last

      get public_matchings_path(member_q: "見知らぬ")
      expect(action_label(response.body, stranger)).to eq "チャットを開く"

      expect do
        post public_chat_rooms_path(customer_id: stranger.id)
        post admin_customer_direct_chat_path(stranger.id)
      end.to change(ChatRoom, :count).by(0).and change(ChatMessage, :count).by(0)
      expect(ChatRoomCustomer.where(customer_id: stranger.id, community_id: nil).count).to eq 1
      expect(response).to have_http_status(:found)
      post public_chat_rooms_path(customer_id: stranger.id)
      expect(response).to redirect_to(public_chat_room_path(room, customer_id: stranger.id))
    end
  end

  context "一般会員" do
    before { sign_in general_customer }

    it "欄が出ず、検索・ページ指定のパラメータを付けても全メンバーを取得できない" do
      get public_matchings_path(member_q: "見知らぬ", member_page: 2)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("メンバーからチャットを始める")
      expect(response.body).not_to include("見知らぬメンバー")
      expect(Nokogiri::HTML(response.body).at_css("#member-directory")).to be_nil
    end

    it "サービスも管理者以外には何も返さない" do
      expect(Chat::AdminMemberDirectory.call(viewer: general_customer, query: "見知らぬ")).to be_nil
      expect(Chat::AdminMemberDirectory.call(viewer: create(:customer, is_owner: :community_owner))).to be_nil
      expect(Chat::AdminMemberDirectory.call(viewer: create(:customer, is_owner: :manager))).to be_nil
    end

    it "相互フォローでない相手との会話は従来どおり作れない" do
      expect do
        post public_chat_rooms_path(customer_id: stranger.id)
      end.not_to change(ChatRoom, :count)
    end
  end
end
