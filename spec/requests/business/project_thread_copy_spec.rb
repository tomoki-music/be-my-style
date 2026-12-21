require "rails_helper"

# NAKAMA: スレッドの「コピーして作成」。設定(説明・見た目・イメージ画像と位置)だけを引き継ぎ、
# 会話・既読・固定・案内・通知・作成者は引き継がないこと、画像が元のスレッドと独立していること、
# 作成権限(3段階)と閲覧権限をコピー画面・保存処理の両方で確かめる。データはすべて架空。
RSpec.describe "Business スレッドのコピーして作成", type: :request do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business", name: "オーナー本人", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "コピー検証コミュニティ") }
  let(:admin) { create(:customer, domain_name: "business", name: "システム管理者", is_owner: :admin, onboarding_done: true) }
  let(:co_manager) { create(:customer, domain_name: "business", name: "共同運営者", onboarding_done: true) }
  let(:creator) { create(:customer, domain_name: "business", name: "プロジェクト作成者", onboarding_done: true) }
  let(:member) { create(:customer, domain_name: "business", name: "承認済みメンバー", onboarding_done: true) }
  let(:non_project) { create(:customer, domain_name: "business", name: "プロジェクト未参加さん", onboarding_done: true) }
  let(:outsider) { create(:customer, domain_name: "business", name: "コミュニティ外さん", onboarding_done: true) }
  let(:suspended) { create(:customer, domain_name: "business", name: "停止中さん", onboarding_done: true) }
  let!(:project) { Project.create!(community: community, customer: creator, title: "コピー検証の企画", thread_creation_policy: :all_members) }
  let!(:other_project) { Project.create!(community: community, customer: creator, title: "別の企画", thread_creation_policy: :all_members) }
  let(:wide) { Rails.root.join("spec/fixtures/files/image_position/wide.png") }
  let(:tall) { Rails.root.join("spec/fixtures/files/image_position/tall.png") }
  let!(:source) do
    ProjectThread.create!(project: project, customer: owner, title: "デザイン相談", description: "配色とレイアウトの相談",
                          list_color: "mint", list_icon: "palette", pinned_at: 1.day.ago).tap do |thread|
      # 画像を付け直すと位置は消える(ImagePositionable)ので、付けてから位置を保存する。
      thread.list_background_image.attach(io: File.open(wide), filename: "wide.png", content_type: "image/png")
      thread.update!(list_background_image_position_x: 20, list_background_image_position_y: 70)
    end
  end

  before do
    [owner, co_manager, creator, member, non_project, suspended].each do |customer|
      CommunityCustomer.create!(community: community, customer: customer)
    end
    CommunityOwner.create!(community: community, customer: co_manager)
    [member, suspended].each do |customer|
      ProjectMember.create!(project: project, customer: customer)
      ProjectMember.create!(project: other_project, customer: customer)
    end
    Business::Memberships::RevokeProjectAccess.call(project: project, customer: suspended, suspend: true, actor: owner)
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  def copy_params(title: "デザイン相談（コピー）", copy_image: "1", **thread_attrs)
    {
      copy_source_id: source.id, copy_image: copy_image,
      project_thread: { title: title, description: "配色とレイアウトの相談", list_color: "mint", list_icon: "palette",
                        list_background_image_position_x: "20", list_background_image_position_y: "70" }.merge(thread_attrs)
    }
  end

  def copy_link
    doc.at_css(%(a[href="#{copy_business_project_thread_path(project, source)}"]))
  end

  describe "コピー画面" do
    before { sign_in member }

    it "元の内容を初期値に入れたフォームを開き、開いただけではスレッドも画像データも作らない" do
      expect {
        get copy_business_project_thread_path(project, source)
      }.to change(ProjectThread, :count).by(0)
        .and change(ActiveStorage::Blob, :count).by(0)
        .and change(ActiveStorage::Attachment, :count).by(0)

      expect(response).to have_http_status(:ok)
      form = doc.at_css(%(form[action="#{business_project_threads_path(project)}"]))
      expect(form).to be_present
      expect(form.at_css("input[name='project_thread[title]']")["value"]).to eq "デザイン相談（コピー）"
      expect(form.at_css("textarea[name='project_thread[description]']").text).to include "配色とレイアウトの相談"
      expect(form.at_css("input[name='project_thread[list_color]'][value='mint']")["checked"]).to be_present
      expect(form.at_css("input[name='project_thread[list_icon]'][value='palette']")["checked"]).to be_present
      expect(form.at_css("input[name='copy_source_id']")["value"]).to eq source.id.to_s
      expect(form.at_css("input[name='copy_image'][type='checkbox']")["checked"]).to be_present
      expect(form.at_css("input[name='project_thread[list_background_image_position_x]']")["value"]).to eq "20.0"
      preview = form.at_css("[data-image-position-image]")
      expect(preview["src"]).to include("wide.png")
      expect(preview["style"]).to include("object-position: 20% 70%")
      expect(doc.at_css("a.ba-btn--secondary[href='#{business_project_thread_path(project, source)}']").text).to include "キャンセル"
    end

    it "タイトルが上限ちょうどでも「（コピー）」を付けて上限内に収める" do
      source.update!(title: "あ" * ProjectThread::TITLE_MAX_LENGTH)
      get copy_business_project_thread_path(project, source)

      title = doc.at_css("input[name='project_thread[title]']")["value"]
      expect(title.length).to eq ProjectThread::TITLE_MAX_LENGTH
      expect(title).to end_with "（コピー）"
    end

    it "画像の無いスレッドでは、画像を引き継ぐ欄を出さない" do
      plain = ProjectThread.create!(project: project, customer: owner, title: "日程調整")
      get copy_business_project_thread_path(project, plain)

      expect(response).to have_http_status(:ok)
      expect(doc.at_css("input[name='copy_image']")).to be_nil
      expect(doc.at_css("input[name='project_thread[title]']")["value"]).to eq "日程調整（コピー）"
    end
  end

  describe "保存" do
    before { sign_in member }

    it "変更した内容で同じプロジェクトに作り、作成者は保存した本人、会話・固定・既読・案内・通知は引き継がない" do
      chat = ProjectChat.create!(project: project, project_thread: source, customer: owner, body: "元スレッドの会話")
      ProjectChatReaction.create!(project_chat: chat, customer: member, reaction_type: "thumbs_up")
      ProjectThreadRead.create!(customer: member, project_thread: source, last_read_chat_id: chat.id)
      ProjectAnnouncement.create!(project: project, project_thread: source, customer: owner, message: "見てください")

      expect {
        post business_project_threads_path(project),
             params: copy_params(title: "配色の相談 第2弾", description: "第2弾の説明", list_color: "rose", list_icon: "",
                                 list_background_image_position_x: "35", list_background_image_position_y: "40")
      }.to change(ProjectThread, :count).by(1)
        .and change(ProjectChat, :count).by(0)
        .and change(ProjectChatReaction, :count).by(0)
        .and change(ProjectThreadRead, :count).by(0)
        .and change(ProjectAnnouncement, :count).by(0)
        .and change(Notification, :count).by(0)

      copied = ProjectThread.order(:id).last
      expect(response).to redirect_to(business_project_thread_path(project, copied))
      expect(copied).to have_attributes(project_id: project.id, customer_id: member.id, title: "配色の相談 第2弾",
                                        description: "第2弾の説明", list_color: "rose", list_icon: nil, pinned_at: nil, general: nil)
      expect(copied.list_background_image_object_position).to eq "35% 40%"
      expect(copied.created_at).to be > source.created_at
      expect(copied.project_chats).to be_empty
      expect(copied.project_thread_reads).to be_empty
      expect(copied.project_announcements).to be_empty

      source.reload
      expect(source).to have_attributes(title: "デザイン相談", pinned_at: be_present, customer_id: owner.id)
      expect(source.project_chats.count).to eq 1
    end

    it "全体トークをコピーしても、新しいスレッドは全体トークにならない" do
      general = ProjectThread.default_for(project)
      post business_project_threads_path(project), params: { copy_source_id: general.id, project_thread: { title: "全体トーク（コピー）" } }

      copied = ProjectThread.order(:id).last
      expect(copied.general).to be_nil
      expect(ProjectThread.default_for(project)).to eq general
    end

    describe "イメージ画像" do
      it "元画像の中身を複製した別の画像として付け、元と新しいスレッドは同じ画像データを共有しない" do
        expect {
          post business_project_threads_path(project), params: copy_params
        }.to change(ActiveStorage::Blob, :count).by(1)

        copied = ProjectThread.order(:id).last
        expect(copied.list_background_image).to be_attached
        expect(copied.list_background_image.blob_id).not_to eq source.list_background_image.blob_id
        expect(copied.list_background_image.blob.key).not_to eq source.list_background_image.blob.key
        expect(copied.list_background_image.blob.checksum).to eq source.list_background_image.blob.checksum
        expect(copied.list_background_image.download).to eq File.binread(wide)
        expect(copied.list_background_image_object_position).to eq "20% 70%"
      end

      it "片方の画像の削除・差し替え・スレッド削除が、もう片方の画像を壊さない" do
        post business_project_threads_path(project), params: copy_params
        copied = ProjectThread.order(:id).last
        source_blob = source.list_background_image.blob
        copied_blob = copied.list_background_image.blob

        # コピー先の画像を差し替えても、元の画像はそのまま。
        sign_in owner
        perform_enqueued_jobs do
          patch business_project_thread_path(project, copied),
                params: { project_thread: { title: copied.title, list_background_image: Rack::Test::UploadedFile.new(tall, "image/png") } }
        end
        expect(ActiveStorage::Blob.exists?(copied_blob.id)).to be false
        expect(source.reload.list_background_image.download).to eq File.binread(wide)

        # 元の画像を削除しても、コピー先の(差し替えた)画像は残る。
        perform_enqueued_jobs do
          patch business_project_thread_path(project, source), params: { project_thread: { title: source.title, remove_list_background_image: "1" } }
        end
        expect(source.reload.list_background_image).not_to be_attached
        expect(ActiveStorage::Blob.exists?(source_blob.id)).to be false
        expect(copied.reload.list_background_image.download).to eq File.binread(tall)
      end

      it "元のスレッドを削除しても、コピー先の画像は残る" do
        post business_project_threads_path(project), params: copy_params
        copied = ProjectThread.order(:id).last

        sign_in owner
        perform_enqueued_jobs { delete business_project_thread_path(project, source) }
        expect(ProjectThread.exists?(source.id)).to be false
        expect(copied.reload.list_background_image.download).to eq File.binread(wide)
      end

      it "引き継がない指定なら画像も位置も付けない" do
        expect {
          post business_project_threads_path(project), params: copy_params(copy_image: "0")
        }.to change(ActiveStorage::Blob, :count).by(0)

        copied = ProjectThread.order(:id).last
        expect(copied.list_background_image).not_to be_attached
        expect(copied.list_background_image_position_x).to be_nil
        expect(copied.list_background_image_position_y).to be_nil
      end

      it "新しい画像を選んだときは新しい画像を使う" do
        post business_project_threads_path(project),
             params: copy_params(list_background_image: Rack::Test::UploadedFile.new(tall, "image/png"),
                                 list_background_image_position_x: "", list_background_image_position_y: "")

        copied = ProjectThread.order(:id).last
        expect(copied.list_background_image.download).to eq File.binread(tall)
        expect(copied.list_background_image_object_position).to be_nil
        expect(source.reload.list_background_image.download).to eq File.binread(wide)
      end
    end

    it "タイトルが上限を超えると、エラー画面にならずコピーのフォームへ戻り、スレッドも画像データも作らない" do
      expect {
        post business_project_threads_path(project), params: copy_params(title: "い" * (ProjectThread::TITLE_MAX_LENGTH + 5))
      }.to change(ProjectThread, :count).by(0).and change(ActiveStorage::Blob, :count).by(0)

      expect(response).to have_http_status(:ok)
      expect(doc.at_css(".ba-errors").text).to include("#{ProjectThread::TITLE_MAX_LENGTH}文字以内")
      expect(doc.at_css("h1").text).to include("コピーして新しいスレッドを作成")
      expect(doc.at_css("input[name='copy_source_id']")["value"]).to eq source.id.to_s
      expect(doc.at_css("input[name='copy_image']")["checked"]).to be_present
      expect(doc.at_css("[data-image-position-image]")["src"]).to include("wide.png")

      post business_project_threads_path(project), params: copy_params(title: "直したタイトル")
      expect(ProjectThread.order(:id).last.title).to eq "直したタイトル"
    end
  end

  describe "権限" do
    def roles
      { admin: admin, owner: owner, co_manager: co_manager, creator: creator, member: member,
        non_project: non_project, outsider: outsider, suspended: suspended }
    end

    {
      "owners_only" => %i[admin owner],
      "managers" => %i[admin owner co_manager creator],
      "all_members" => %i[admin owner co_manager creator member]
    }.each do |policy, allowed|
      it "設定「#{policy}」では、作成できる人だけにボタンを出し、コピー画面と保存の直接リクエストも同じ判定で拒否する" do
        project.update!(thread_creation_policy: policy)

        roles.each do |role, customer|
          can_copy = allowed.include?(role)
          sign_in customer

          get business_project_thread_path(project, source)
          if %i[admin owner co_manager creator member].include?(role)
            expect(copy_link.present?).to eq(can_copy), "#{role} のボタン"
          else
            expect(response).to be_redirect, "#{role} は詳細を閲覧できない"
          end

          get copy_business_project_thread_path(project, source)
          if can_copy
            expect(response).to have_http_status(:ok), "#{role} のコピー画面"
          else
            expect(response).to be_redirect, "#{role} のコピー画面"
          end

          expect {
            post business_project_threads_path(project), params: copy_params(title: "#{role}のコピー")
          }.to change(ProjectThread, :count).by(can_copy ? 1 : 0)
          expect(response).to be_redirect
          sign_out customer
        end
      end
    end

    it "別プロジェクトのスレッドはコピー元に指定できない(画面・保存とも 404 で、画像も作らない)" do
      foreign = ProjectThread.create!(project: other_project, customer: owner, title: "別企画の話題").tap do |thread|
        thread.list_background_image.attach(io: File.open(wide), filename: "wide.png", content_type: "image/png")
      end
      sign_in member

      expect { get copy_business_project_thread_path(project, foreign) }.to raise_error(ActiveRecord::RecordNotFound)

      sign_in member
      expect {
        expect {
          post business_project_threads_path(project), params: copy_params.merge(copy_source_id: foreign.id)
        }.to raise_error(ActiveRecord::RecordNotFound)
      }.to change(ProjectThread, :count).by(0).and change(ActiveStorage::Blob, :count).by(0)
    end

    it "アクセス停止中の人は、別に参加しているプロジェクトを経由しても停止中のプロジェクトのスレッドをコピーできない" do
      sign_in suspended

      get copy_business_project_thread_path(project, source)
      expect(response).to be_redirect

      expect {
        expect {
          post business_project_threads_path(other_project), params: copy_params
        }.to raise_error(ActiveRecord::RecordNotFound)
      }.to change(ProjectThread, :count).by(0)
    end
  end
end
