require 'rails_helper'

RSpec.describe "chat_roomsコントローラーのテスト", type: :request do
  let(:customer) { create(:customer) }
  let(:other_customer) { create(:customer) }
  let(:third_customer) { create(:customer) }
  let(:chat_room) { create(:chat_room) }
  let!(:chat_room_customer) { create(:chat_room_customer, customer: other_customer, chat_room: chat_room) }
  let(:community) { create(:community) }

  # プロフィール画面は同じコミュニティのメンバーだけが見られるため、ボタン表示の確認では同じコミュニティへ所属させる。
  def share_community!(*members)
    shared_room = create(:chat_room)
    shared_community = create(:community)
    members.each { |member| create(:chat_room_customer, chat_room: shared_room, customer: member, community: shared_community) }
  end

  describe 'ログイン済み' do
    before do
      sign_in customer
    end
    context "チャットルームが正しく作成(create)される" do
      it '相互フォローの相手とはチャットルームが１つ作成されること' do
        Relationship.create!(follower_id: customer.id, followed_id: other_customer.id)
        Relationship.create!(follower_id: other_customer.id, followed_id: customer.id)

        expect do
          post public_chat_rooms_path(customer_id: other_customer.id)
        end.to change(ChatRoom, :count).by(1)
      end
    end

    context "相互フォローでない相手とチャットルームを作成しようとした場合" do
      it '一般会員はチャットルームを作成できないこと' do
        Relationship.create!(follower_id: customer.id, followed_id: other_customer.id)

        expect do
          post public_chat_rooms_path(customer_id: other_customer.id)
        end.not_to change { [ChatRoom.count, ChatRoomCustomer.count] }
        expect(response.status).to eq 302
        expect(flash[:alert]).to include("相互フォロー")
      end

      it 'プロフィールにチャットボタンが表示されないこと' do
        share_community!(customer, other_customer)
        get public_customer_path(other_customer)
        expect(response.status).to eq 200

        expect(response.body).not_to include(%(href="#{public_chat_rooms_path(customer_id: other_customer.id)}"))
      end
    end

    context "退会済みユーザーIDを直接指定してチャットルームを作成しようとした場合" do
      let(:withdrawn_customer) { create(:customer, is_deleted: true) }

      it "ChatRoom・ChatRoomCustomerが作成されないこと" do
        expect do
          post public_chat_rooms_path(customer_id: withdrawn_customer.id)
        end.not_to change { [ChatRoom.count, ChatRoomCustomer.count] }
      end

      it "500エラーにならず安全にリダイレクトされること" do
        post public_chat_rooms_path(customer_id: withdrawn_customer.id)

        expect(response.status).to eq 302
      end
    end
    context "チャットルームが正しく表示(show)される" do
      before do
        # showはDM参加者のみ閲覧できるため、customer自身もこのchat_roomの参加者として登録する
        # (トップレベルのlet!はother_customerしか登録していない)。
        # また、このコンテキストは通常のDM show(public_chat_room_path)を検証する意図であり、
        # 元々community_show_public_chat_rooms_pathを呼んでいたのは経路違いの誤りだったため修正する。
        create(:chat_room_customer, chat_room: chat_room, customer: customer)
        get public_chat_room_path(chat_room, customer_id: other_customer.id)
      end
      it 'リクエストは200 OKとなること' do
        expect(response.status).to eq 200
      end
      it 'タイトルが正しく表示されていること' do
        expect(response.body).to include("チャットルームへようこそ!")
      end
    end
    context "DMチャットルーム(show)の右側詳細パネルの相手画像" do
      before do
        create(:chat_room_customer, chat_room: chat_room, customer: customer)
        other_customer.update!(introduction: "よろしくお願いします")
        get public_chat_room_path(chat_room, customer_id: other_customer.id)
      end

      let(:doc) { Nokogiri::HTML(response.body) }

      it "相手画像が PR #169 の共通枠クラス(user-profile-image / user-profile-image-frame)で描画されること" do
        frame = doc.at_css(".partner-container .img-container .user-profile-image-frame")
        image = doc.at_css(".partner-container .img-container img.user-profile-image")

        expect(frame).to be_present
        expect(image).to be_present
      end

      it "相手の名前・自己紹介が画像とは別のテキスト領域に配置されること" do
        text_container = doc.at_css(".partner-container .text-container")

        expect(text_container).to be_present
        expect(text_container.at_css(".card-title")).to be_present
        expect(text_container.at_css(".card-text")).to be_present
        # 画像は .img-container 側にあり、テキスト領域には含まれない。
        expect(text_container.at_css("img.user-profile-image")).to be_nil
      end

      it "メッセージ本文の小アイコンには詳細パネル用の画像クラスを出力しないこと" do
        expect(doc.css(".message-container .user-profile-image")).to be_empty
      end
    end
    context "DMチャットルーム(show)の退会済み相手・投稿者表示" do
      before do
        create(:chat_room_customer, chat_room: chat_room, customer: customer)
      end

      it "退会済みの相手の名前・プロフィールリンクを表示せず「退会済みユーザー」と表示すること" do
        other_customer.update!(is_deleted: true)
        get public_chat_room_path(chat_room, customer_id: other_customer.id)

        expect(response.body).to include("退会済みユーザー")
        expect(response.body).not_to include(other_customer.name)
        expect(response.body).not_to include(%(href="#{public_customer_path(other_customer)}"))
      end

      it "退会済みの投稿者のメッセージ本文は残り、投稿者名が匿名化されること" do
        create(:chat_message, customer: other_customer, chat_room: chat_room, content: "よろしくお願いします")
        other_customer.update!(is_deleted: true)

        get public_chat_room_path(chat_room, customer_id: other_customer.id)

        expect(response.body).to include("よろしくお願いします")
        expect(response.body).to include("退会済みユーザー")
      end
    end

    context "後方互換性(要件11)のテスト" do
      before do
        create(:chat_room_customer, chat_room: chat_room, customer: customer)
      end

      it "content_format が plain(Markdown対応以前)の既存メッセージは記号がそのままプレーン表示されること" do
        create(:chat_message, customer: other_customer, chat_room: chat_room, content: "*これは強調ではない*")
        get public_chat_room_path(chat_room, customer_id: other_customer.id)
        expect(response.body).to include("*これは強調ではない*")
        expect(response.body).not_to include("<em>これは強調ではない</em>")
      end

      it "content_format が markdown の新規メッセージはHTMLに変換されて表示されること" do
        create(:chat_message, :markdown, customer: other_customer, chat_room: chat_room, content: "**これは強調**")
        get public_chat_room_path(chat_room, customer_id: other_customer.id)
        expect(response.body).to include("<strong>これは強調</strong>")
      end
    end
    context "コミュニティチャットルームが正しく作成(create)される" do
      before { CommunityCustomer.find_or_create_by!(customer: customer, community: community) }

      it 'コミュニティチャットルームが１つ作成されること' do
        expect do
          post community_create_public_chat_rooms_path(community_id: community.id)
        end.to change(ChatRoom, :count).by(1)
      end
    end
    context "同じコミュニティメンバーでなければチャットルームは作成(community_create)されない" do
      before do
        sign_in third_customer
      end
      it 'チャットルームに入れずページリダイレクトされること' do
        post community_create_public_chat_rooms_path(community_id: community.id)
        expect(response.status).to eq 302
      end
    end
    context "コミュニティのチャットルームが正しく表示(show)される" do
      let(:community_chat_room) { create(:chat_room) }

      before do
        # community_showはコミュニティメンバーのみ閲覧できるため、customerをこの
        # community_chat_roomのメンバー(ChatRoomCustomer+CommunityCustomer)として登録する。
        # トップレベルのchat_room(DM用、community: nil)とは別のコミュニティ専用chat_roomを使う。
        create(:chat_room_customer, chat_room: community_chat_room, customer: customer, community: community)
        CommunityCustomer.find_or_create_by!(customer: customer, community: community)
        get community_show_public_chat_rooms_path(community_chat_room)
      end
      it 'リクエストは200 OKとなること' do
        expect(response.status).to eq 200
      end
      it 'タイトルが正しく表示されていること' do
        expect(response.body).to include("コミュニティチャットルームへようこそ!")
      end
    end

    context "コミュニティチャットルーム(show)の右側詳細パネルのコミュニティ画像" do
      let(:community_chat_room) { create(:chat_room) }
      let(:doc) { Nokogiri::HTML(response.body) }

      before do
        create(:chat_room_customer, chat_room: community_chat_room, customer: customer, community: community)
        CommunityCustomer.find_or_create_by!(customer: customer, community: community)
        get community_show_public_chat_rooms_path(community_chat_room)
      end

      it "コミュニティ画像が詳細パネル用の画像クラス(chat-partner-community-image)で描画されること" do
        image = doc.at_css(".partner-container .img-container img.chat-partner-community-image")

        expect(image).to be_present
      end

      it "画像未登録時はデフォルト画像を同じクラスで描画すること" do
        image = doc.at_css(".partner-container .img-container img.chat-partner-community-image")

        expect(image["src"]).to match(/no_image/)
      end

      it "コミュニティ名・説明が画像とは別のテキスト領域に配置されること" do
        text_container = doc.at_css(".partner-container .text-container")

        expect(text_container).to be_present
        expect(text_container.at_css(".card-title").text).to include(community.name)
        expect(text_container.at_css("img")).to be_nil
      end
    end

    context "非参加者は他人のDMチャットルームを一覧閲覧できないこと" do
      it "参加していないchat_roomのIDを直接指定しても404となり、内容が漏れないこと" do
        get public_chat_room_path(chat_room, customer_id: other_customer.id)
        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include("チャットルームへようこそ!")
      end
    end

    context "非参加者は未参加コミュニティのチャットルームを一覧閲覧できないこと" do
      let(:community_chat_room) { create(:chat_room) }
      let(:member) { create(:customer) }

      before do
        create(:chat_room_customer, chat_room: community_chat_room, customer: member, community: community)
        CommunityCustomer.find_or_create_by!(customer: member, community: community)
      end

      it "参加していないコミュニティのchat_room IDを直接指定しても404となり、内容が漏れないこと" do
        get community_show_public_chat_rooms_path(community_chat_room)
        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include("コミュニティチャットルームへようこそ!")
      end
    end
  end
  describe "システム管理者からの個別チャット" do
    let(:admin_customer) { create(:customer, is_owner: :admin) }

    it '相互フォローなしでもプロフィールにチャットボタンが表示され、チャットルームを作成して送信できること' do
      share_community!(admin_customer, third_customer)
      sign_in admin_customer
      get public_customer_path(third_customer)
      expect(response.status).to eq 200
      expect(response.body).to include(%(href="#{public_chat_rooms_path(customer_id: third_customer.id)}"))

      expect do
        post public_chat_rooms_path(customer_id: third_customer.id)
      end.to change(ChatRoom, :count).by(1)

      room = ChatRoom.last
      expect(response).to redirect_to(public_chat_room_path(room, customer_id: third_customer.id))

      expect do
        post public_chat_messages_path, params: { chat_message: { chat_room_id: room.id, content: "運営からのご連絡です" } }
      end.to change(ChatMessage, :count).by(1)
    end

    it '退会済みの会員とはチャットルームを作成できないこと' do
      sign_in admin_customer
      withdrawn = create(:customer, is_deleted: true)

      expect do
        post public_chat_rooms_path(customer_id: withdrawn.id)
      end.not_to change(ChatRoom, :count)
    end

    context "管理者から着信した一般会員" do
      let!(:room) do
        sign_in admin_customer
        post public_chat_rooms_path(customer_id: third_customer.id)
        sign_out admin_customer
        ChatRoom.last
      end

      before { sign_in third_customer }

      it '既存の会話には返信できること' do
        post public_chat_rooms_path(customer_id: admin_customer.id)
        expect(response).to redirect_to(public_chat_room_path(room, customer_id: admin_customer.id))

        expect do
          post public_chat_messages_path, params: { chat_message: { chat_room_id: room.id, content: "承知しました" } }
        end.to change(ChatMessage, :count).by(1)
      end

      it '相互フォローでない他の会員とは新しく始められず、管理者のプロフィールにもボタンは出ないこと' do
        share_community!(admin_customer, third_customer)
        get public_customer_path(admin_customer)
        expect(response.status).to eq 200
        expect(response.body).not_to include(%(href="#{public_chat_rooms_path(customer_id: admin_customer.id)}"))

        expect do
          post public_chat_rooms_path(customer_id: other_customer.id)
        end.not_to change(ChatRoom, :count)
      end
    end

    %i[community_owner manager].each do |role|
      it "#{role} には相互フォローの例外を適用しないこと" do
        sign_in create(:customer, is_owner: role)

        expect do
          post public_chat_rooms_path(customer_id: third_customer.id)
        end.not_to change(ChatRoom, :count)
      end
    end
  end

  describe '非ログイン' do
    context "チャットルームが正しく作成(create)されない" do
      before do
        post public_chat_rooms_path(customer_id: other_customer.id)
      end
      it 'リクエストは302 Foundとなること' do
        expect(response.status).to eq 302
      end
    end
    context "チャットルームへ遷移(show)されない" do
      before do
        get public_chat_room_path(chat_room)
      end
      it 'リクエストは302 Foundとなること' do
        expect(response.status).to eq 302
      end
    end
  end
end
