require "rails_helper"

# NAKAMA の個別メッセージ: 運営者(システム管理者・オーナー・運営者)から管理対象のメンバーへ始め、メンバーは返信できる。
RSpec.describe "Business 個別メッセージ", type: :request do
  include ActiveJob::TestHelper

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let!(:music_domain) { Domain.find_or_create_by!(name: "music") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", confirm_mail: true) }
  let(:operator) { create(:customer, name: "運営者", domain_name: "business", confirm_mail: true) }
  let(:admin) { create(:customer, name: "システム管理者", domain_name: "business", is_owner: :admin) }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:member) { create(:customer, name: "メンバー", domain_name: "business", confirm_mail: true) }
  let(:other_member) { create(:customer, name: "別のメンバー", domain_name: "business", confirm_mail: true) }
  let(:other_owner) { create(:customer, name: "別コミュニティのオーナー", domain_name: "business") }
  let(:other_community) { create(:community, name: "別の部", owner: other_owner, domain: business_domain) }
  let(:outsider) { create(:customer, name: "部外者", domain_name: "business") }

  before do
    CommunityCustomer.create!(community: community, customer: owner)
    CommunityCustomer.create!(community: community, customer: operator)
    CommunityOwner.create!(community: community, customer: operator)
    CommunityCustomer.create!(community: community, customer: member)
    CommunityCustomer.create!(community: community, customer: other_member)
    CommunityCustomer.create!(community: other_community, customer: other_owner)
  end

  def start_with(customer)
    post business_direct_messages_path, params: { customer_id: customer.id }
  end

  def send_message(conversation, body)
    post business_direct_message_messages_path(conversation), params: { business_direct_message: { body: body } }
  end

  def conversation_between(a, b)
    BusinessDirectConversation.between(a, b)
  end

  describe "始められる人" do
    it "コミュニティのオーナー・運営者・システム管理者は、参加メンバーとの会話を始められる" do
      [owner, operator, admin].each do |staff|
        sign_in staff
        start_with(member)
        conversation = conversation_between(staff, member)
        expect(conversation).to be_present, "#{staff.name} が始められない"
        expect(response).to redirect_to(business_direct_message_path(conversation))
        expect(conversation.started_by).to eq staff
      end
    end

    it "メンバーからは始められない(返信のみ)。管理対象でない相手・別コミュニティの運営者からも始められない" do
      sign_in member
      start_with(other_member)
      expect(conversation_between(member, other_member)).to be_nil
      start_with(owner)
      expect(conversation_between(member, owner)).to be_nil
      expect(flash[:alert]).to eq "この方には個別メッセージを送れません。"

      sign_in other_owner
      start_with(member)
      expect(conversation_between(other_owner, member)).to be_nil

      sign_in owner
      start_with(outsider)
      expect(conversation_between(owner, outsider)).to be_nil
    end

    it "プライベートプロジェクトに招待で参加し、親コミュニティに所属していない人にも、親コミュニティのオーナーから始められる" do
      secret = Project.create!(community: community, customer: owner, title: "ひみつ", visibility: :private)
      invited = create(:customer, name: "招待された人", domain_name: "business")
      ProjectMember.create!(project: secret, customer: invited)

      sign_in operator
      start_with(invited)
      expect(conversation_between(operator, invited)).to be_present
    end

    it "アクセス停止中・退会済み・NAKAMA を使っていない人とは始められない" do
      Business::Memberships::RevokeCommunityAccess.call(community: community, customer: member, suspend: true, actor: owner)
      music_only = create(:customer, domain_name: "music")
      CommunityCustomer.create!(community: community, customer: music_only)
      withdrawn = create(:customer, domain_name: "business")
      CommunityCustomer.create!(community: community, customer: withdrawn)
      withdrawn.update_columns(is_deleted: true)

      sign_in owner
      [member, music_only, withdrawn].each do |target|
        start_with(target)
        expect(conversation_between(owner, target)).to be_nil
      end
    end

    it "会話は2人の組につき1つ(もう一度始めても、相手側から開いても同じ会話)" do
      sign_in owner
      start_with(member)
      start_with(member)
      sign_in admin
      start_with(owner) # 管理者 → オーナー は別の組
      expect(BusinessDirectConversation.count).to eq 2

      sign_in owner
      conversation = conversation_between(owner, member)
      send_message(conversation, "こんにちは")
      sign_in member
      start_with(owner) # メンバーからは始められないが、既にある会話には案内する
      expect(response).to redirect_to(business_direct_message_path(conversation))
      expect(BusinessDirectConversation.where(customer_low_id: [owner.id, member.id].min, customer_high_id: [owner.id, member.id].max).count).to eq 1
    end
  end

  describe "送信・返信・閲覧" do
    let!(:conversation) { BusinessDirectConversation.find_or_start!(owner, member) }

    it "運営者が送り、メンバーが返信できる。自分は右・相手は左に表示される" do
      sign_in owner
      send_message(conversation, "来週の打ち合わせについて")
      expect(response).to redirect_to(business_direct_message_path(conversation, anchor: "dm-message-#{conversation.messages.last.id}"))

      sign_in member
      get business_direct_message_path(conversation)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css(".ba-bubble:not(.ba-bubble--mine) .ba-bubble__name").text).to eq "オーナー"
      send_message(conversation, "承知しました")
      expect(conversation.messages.pluck(:customer_id, :body)).to eq [[owner.id, "来週の打ち合わせについて"], [member.id, "承知しました"]]

      get business_direct_message_path(conversation)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css(".ba-bubble--mine .ba-bubble__body").text).to include("承知しました")
    end

    it "会話の2人以外は閲覧・送信できない" do
      sign_in other_member
      expect { get business_direct_message_path(conversation) }.to raise_error(ActiveRecord::RecordNotFound)
      sign_in other_member # 例外の後はログインが引き継がれないため、ログインし直す
      expect { send_message(conversation, "割り込み") }.to raise_error(ActiveRecord::RecordNotFound)
      expect(conversation.messages.count).to eq 0
    end

    it "メンバーがアクセス停止されたら、どちらからも送れない(履歴は読める)" do
      sign_in owner
      send_message(conversation, "停止前")
      Business::Memberships::RevokeCommunityAccess.call(community: community, customer: member, suspend: true, actor: owner)

      send_message(conversation, "停止後")
      sign_in member
      send_message(conversation, "停止後の返信")
      expect(conversation.messages.pluck(:body)).to eq ["停止前"]

      get business_direct_message_path(conversation)
      expect(response.body).to include("この会話には送信できません", "停止前")
      expect(Nokogiri::HTML(response.body).at_css("form.business-chat-form")).to be_nil
    end

    it "運営者を外れた人の会話も、相手が管理対象でなくなれば送れない(相手が退会した場合も)" do
      staff_conversation = BusinessDirectConversation.find_or_start!(operator, other_member)
      CommunityOwner.where(community: community, customer: operator).destroy_all
      CommunityCustomer.where(community: community, customer: operator).destroy_all
      sign_in operator
      send_message(staff_conversation, "解除後")
      expect(staff_conversation.messages.count).to eq 0

      member.update_columns(is_deleted: true)
      sign_in owner
      send_message(conversation, "退会後")
      expect(conversation.messages.count).to eq 0
    end

    it "添付は会話の2人だけが開ける" do
      sign_in owner
      post business_direct_message_messages_path(conversation), params: {
        business_direct_message: { body: "資料です", attachments: [fixture_file_upload(Rails.root.join("spec/fixtures/files/business_chat/photo.png"), "image/png")] }
      }
      attachment = conversation.messages.last.attachments.first

      get business_chat_attachment_path(attachment.id)
      expect(response).to have_http_status(:found)
      sign_in member
      get business_chat_attachment_path(attachment.id)
      expect(response).to have_http_status(:found)
      sign_in other_member
      get business_chat_attachment_path(attachment.id)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "通知" do
    let!(:conversation) { BusinessDirectConversation.find_or_start!(owner, member) }

    it "受け取った人に画面内の通知とメールが届き、通知から会話を開ける。メールに本文は載せない" do
      sign_in owner
      expect { send_message(conversation, "ひみつの相談です") }
        .to have_enqueued_mail(BusinessDirectMessageMailer, :new_message_mail).exactly(1).times
      notification = Notification.find_by!(action: "business_direct_message", visited_id: member.id)
      expect(notification.visitor).to eq owner

      perform_enqueued_jobs
      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq [member.email]
      expect(mail.subject).to eq "【NAKAMA】オーナーさんから個別メッセージが届きました"
      expect(mail[:from].display_names).to eq ["NAKAMA運営事務局"]
      expect(mail.body.decoded).to include("/business/messages/#{conversation.id}")
      expect(mail.body.decoded).not_to include("ひみつの相談です")

      sign_in member
      get business_notifications_path
      doc = Nokogiri::HTML(response.body)
      item = doc.css(".ba-notifications li").find { |li| li.text.include?("オーナーから個別メッセージが届きました") }
      expect(item).to be_present
      expect(item.at_css("a")["href"]).to eq business_direct_message_path(conversation)
    end

    it "既存の通知設定に従う(メールオフならメールなし、画面内オフなら一覧に出さない)" do
      BusinessNotificationSetting.create!(customer: member, email_enabled: false, in_app_enabled: false)
      sign_in owner
      expect { send_message(conversation, "設定確認") }.not_to have_enqueued_mail(BusinessDirectMessageMailer, :new_message_mail)
      expect(Notification.find_by!(action: "business_direct_message", visited_id: member.id).hidden_in_app).to be true
    end

    it "送信の後で会話が無効になったら、メールは送らない" do
      sign_in owner
      send_message(conversation, "停止直前")
      Business::Memberships::RevokeCommunityAccess.call(community: community, customer: member, suspend: true, actor: owner)
      perform_enqueued_jobs
      expect(ActionMailer::Base.deliveries.map(&:to)).not_to include([member.email])
    end
  end

  describe "画面の入口" do
    it "運営者には管理画面とプロフィールに「メッセージ」が出て、メンバーには運営者のプロフィールにも出ない" do
      sign_in owner
      get business_permits_path(community)
      expect(Nokogiri::HTML(response.body).css("form[action='#{business_direct_messages_path}'] input[name='customer_id']").map { |i| i["value"].to_i })
        .to include(member.id, other_member.id)
      get business_customer_path(member)
      expect(response.body).to include("#{member.name}さんにメッセージを送る")

      sign_in member
      get business_customer_path(owner)
      expect(response.body).not_to include("メッセージを送る")
      get business_direct_messages_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("メッセージはまだありません")
    end
  end

  it "会話の見出しに「一番上へ」「一番下へ」、会話カードの外の最下部に「一覧に戻る」を置く" do
    conversation = BusinessDirectConversation.find_or_start!(owner, member)
    messages = 2.times.map { |i| conversation.messages.create!(customer: owner, body: "#{i}件目") }
    sign_in member
    get business_direct_message_path(conversation)
    doc = Nokogiri::HTML(response.body)
    expect(doc.css(".ba-dm-header__jumps a").map { |a| [a.text.strip, a["href"]] })
      .to eq [["一番上へ", "#dm-message-#{messages.first.id}"], ["一番下へ", "#dm-message-#{messages.last.id}"]]
    expect(doc.at_css(".ba-conversation .ba-thread-back")).to be_nil
    back = doc.at_css(".ba-conversation ~ .ba-thread-back a.ba-btn--primary")
    expect(back.text.strip).to eq "一覧に戻る"
    expect(back["href"]).to eq business_direct_messages_path
    expect(doc.at_css(".ba-breadcrumb a").text).to eq "メッセージ"
  end

  describe "メッセージの入口" do
    def index_page(params = {})
      get business_direct_messages_path, params: params
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    def recipient_ids(doc)
      doc.css("#dm-recipients input[name='customer_id']").map { |input| input["value"].to_i }
    end

    def conversation_names(doc)
      doc.css("#dm-conversations .ba-dm-list__name").map { |el| el.text.strip }
    end

    def message_in(conversation, from:, body: "本文")
      conversation.messages.create!(customer: from, body: body)
    end

    it "役割ごとに、始められる相手だけを出す" do
      outsider
      sign_in owner
      expect(recipient_ids(index_page)).to contain_exactly(operator.id, member.id, other_member.id)
      sign_in operator
      expect(recipient_ids(index_page)).to contain_exactly(owner.id, member.id, other_member.id)
      sign_in other_owner
      expect(recipient_ids(index_page)).to eq []
      sign_in admin
      expect(recipient_ids(index_page)).to contain_exactly(owner.id, operator.id, member.id, other_member.id, other_owner.id, outsider.id)

      sign_in member
      doc = index_page
      expect(doc.at_css("#dm-recipients")).to be_nil
      expect(doc.at_css("#dm-conversations")).to be_present
    end

    it "会話のある相手は会話の側にだけ出し、開くと既存の会話を使う。メッセージの無い会話の相手は候補に残り、始めても増えない" do
      conversation = BusinessDirectConversation.find_or_start!(owner, member)
      message_in(conversation, from: owner)
      empty = BusinessDirectConversation.find_or_start!(owner, other_member)

      sign_in owner
      doc = index_page
      expect(conversation_names(doc)).to eq ["メンバー"]
      expect(doc.at_css("#dm-conversations a.ba-dm-list__item")["href"]).to eq business_direct_message_path(conversation)
      expect(recipient_ids(doc)).to contain_exactly(operator.id, other_member.id)
      expect { start_with(other_member) }.not_to change(BusinessDirectConversation, :count)
      expect(response).to redirect_to(business_direct_message_path(empty))

      sign_in member
      expect(conversation_names(index_page)).to eq ["オーナー"]
    end

    it "検索・件数・パラメータの指定で、権限の無い人や退会した相手の名前を知らせない" do
      outsider
      sign_in owner
      doc = index_page(q: "部外者", recipient_page: 1)
      expect(recipient_ids(doc)).to eq []
      expect(doc.css(".ba-count")).to be_empty
      expect(recipient_ids(index_page(q: "別の"))).to eq [other_member.id]
      expect(recipient_ids(index_page(q: "%"))).to eq []

      sign_in member
      doc = index_page(q: "オーナー")
      expect(doc.at_css("#dm-recipients")).to be_nil
      expect(doc.css(".ba-dm-list__name")).to be_empty

      message_in(BusinessDirectConversation.find_or_start!(owner, member), from: owner)
      member.update_columns(is_deleted: true)
      sign_in owner
      expect(conversation_names(index_page)).to eq [ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL]
      expect(conversation_names(index_page(q: "メンバー"))).to eq []
    end

    it "権限を失った過去の会話は一覧に残って閲覧でき、相手は候補に出ない" do
      conversation = BusinessDirectConversation.find_or_start!(owner, member)
      message_in(conversation, from: owner, body: "以前の連絡")
      Business::Memberships::RevokeCommunityAccess.call(community: community, customer: member, suspend: true, actor: owner)

      sign_in owner
      doc = index_page
      expect(conversation_names(doc)).to eq ["メンバー"]
      expect(recipient_ids(doc)).not_to include(member.id)
      get business_direct_message_path(conversation)
      expect(response.body).to include("以前の連絡", "この会話には送信できません")
    end

    it "人数が多いときはページ送りになり、人数が増えても SQL の数は増えない" do
      sign_in owner
      count_queries = lambda do
        count = 0
        counter = ->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { index_page }
        count
      end
      index_page
      few = count_queries.call

      25.times do |i|
        customer = create(:customer, name: format("追加%02d", i), domain_name: "business", confirm_mail: true)
        CommunityCustomer.create!(community: community, customer: customer)
        message_in(BusinessDirectConversation.find_or_start!(owner, customer), from: customer) if i >= 22
      end
      expect(count_queries.call).to be <= few + 8 # 会話の一覧が加わった分(人数には比例しない)

      first = recipient_ids(index_page)
      second = recipient_ids(index_page(recipient_page: 2))
      expect(first.size).to eq 20
      expect((first + second).uniq.size).to eq 25 # 運営者・メンバー2人 + 追加22人
    end
  end
end
