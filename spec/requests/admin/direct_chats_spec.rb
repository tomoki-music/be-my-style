require "rails_helper"

RSpec.describe "Admin::DirectChats(メンバー一覧の個別メッセージ)", type: :request do
  let(:admin) { create(:admin) }
  # ID=1 の会員だけがプロフィール閲覧制限を免除されるため、ID=1 以外の管理者で確認する。
  let!(:first_customer) { create(:customer) }
  let(:admin_customer) { create(:customer, is_owner: :admin) }
  let(:general_customer) { create(:customer) }
  # 管理者とも一般会員とも共通コミュニティ・フォロー関係のない相手。
  let!(:target) { create(:customer, name: "連絡先メンバー") }

  def entry_href(customer)
    %(href="#{admin_customer_direct_chat_path(customer.id)}")
  end

  context "システム管理者の会員アカウント(ID=1以外)と管理画面にログインしている場合" do
    before do
      expect(admin_customer.id).not_to eq 1
      sign_in admin_customer
      sign_in admin
    end

    it "メンバー一覧の行に入口が出て、共通コミュニティのない相手との会話を本文を送らずに開ける" do
      get admin_homes_top_path
      expect(response.body).to include(entry_href(target))
      expect(response.body).not_to include(entry_href(admin_customer))

      expect do
        post admin_customer_direct_chat_path(target.id)
      end.to change(ChatRoom, :count).by(1).and change(ChatMessage, :count).by(0)

      room = ChatRoom.last
      expect(room.chat_room_customers.where(community_id: nil).pluck(:customer_id)).to contain_exactly(admin_customer.id, target.id)
      expect(response).to redirect_to(public_chat_room_path(room, customer_id: target.id))

      follow_redirect!
      expect(response).to have_http_status(:ok)
    end

    it "同じ相手の会話を重複して作らず、既存の会話を開く(公開側の作成処理とも共有)" do
      post admin_customer_direct_chat_path(target.id)
      room = ChatRoom.last

      expect do
        post admin_customer_direct_chat_path(target.id)
        post public_chat_rooms_path(customer_id: target.id)
      end.not_to change(ChatRoom, :count)
      expect(response).to redirect_to(public_chat_room_path(room, customer_id: target.id))
    end

    it "プロフィールの閲覧権限は変えない(共通コミュニティがなければ見られない)" do
      get public_customer_path(target)

      expect(response).to redirect_to(public_communities_path)
    end

    it "自分自身・退会済み会員とは会話を作らない" do
      withdrawn = create(:customer, is_deleted: true)
      get admin_homes_top_path
      expect(response.body).not_to include(entry_href(withdrawn))

      expect do
        post admin_customer_direct_chat_path(admin_customer.id)
        post admin_customer_direct_chat_path(withdrawn.id)
      end.not_to change(ChatRoom, :count)
      expect(flash[:alert]).to include("始められません")
    end

    it "受け取った会員は既存の会話に返信できるが、会話の参加者でない会員は投稿できない" do
      post admin_customer_direct_chat_path(target.id)
      room = ChatRoom.last
      sign_out admin_customer

      sign_in target
      expect do
        post public_chat_messages_path, params: { chat_message: { chat_room_id: room.id, content: "承知しました" } }
      end.to change(ChatMessage, :count).by(1)
      sign_out target

      sign_in general_customer
      expect do
        post public_chat_messages_path, params: { chat_message: { chat_room_id: room.id, content: "割り込み" } }
      end.not_to change(ChatMessage, :count)
    end
  end

  context "管理画面にはログインしているが、会員アカウントが一般会員の場合" do
    before do
      sign_in general_customer
      sign_in admin
    end

    it "入口を出さず、直接送っても会話を作らない" do
      get admin_homes_top_path
      expect(response.body).not_to include(entry_href(target))
      expect(response.body).to include("システム管理者の会員アカウントでもログインしているときに使えます")

      expect do
        post admin_customer_direct_chat_path(target.id)
      end.not_to change(ChatRoom, :count)
      expect(response).to redirect_to(admin_homes_top_path)
    end
  end

  context "一般会員(管理画面にログインしていない)の場合" do
    before { sign_in general_customer }

    it "管理画面の入口を使えない" do
      expect do
        post admin_customer_direct_chat_path(target.id)
      end.not_to change(ChatRoom, :count)
      expect(response).to have_http_status(:found)
      expect(response).not_to redirect_to(%r{/chat_rooms/})
    end
  end

  context "システム管理者の会員アカウントだが、管理画面にログインしていない場合" do
    before { sign_in admin_customer }

    it "管理画面の入口は使えない(サーバー側で管理画面ログインを求める)" do
      expect do
        post admin_customer_direct_chat_path(target.id)
      end.not_to change(ChatRoom, :count)
      expect(response).not_to redirect_to(%r{/chat_rooms/})
    end
  end
end
