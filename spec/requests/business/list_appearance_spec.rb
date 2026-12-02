require "rails_helper"

# NAKAMA のコミュニティ・プロジェクト・スレッドの「一覧での見た目」(背景色・アイコン・背景画像)。
# 設定は各対象の編集権限に従い、未設定なら一覧は現在の見た目のまま。カバー画像・音楽側・吹き出しは変えない。
RSpec.describe "Business 一覧での見た目", type: :request do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画") }
  let(:thread_record) { ProjectThread.create!(project: project, customer: owner, title: "デザイン相談") }

  def image(name = "wide.png", content_type = "image/png")
    fixture_file_upload(Rails.root.join("spec/fixtures/files/image_position", name), content_type)
  end

  def page
    Nokogiri::HTML(response.body)
  end

  before do
    CommunityCustomer.find_or_create_by!(community: community, customer: owner)
    CommunityCustomer.find_or_create_by!(community: community, customer: member)
    ProjectMember.create!(project: project, customer: member)
  end

  describe "編集画面と保存" do
    it "コミュニティ: 背景色・アイコン・背景画像を保存でき、カバー画像は変わらない" do
      community.community_image.attach(image("tall.png"))
      cover_blob = community.community_image.blob

      sign_in owner
      get edit_business_community_path(community)
      expect(page.css("input[name='community[list_color]']").map { |i| i["value"] }).to include("", "sky", "peach")
      expect(page.css("input[name='community[list_icon]']").map { |i| i["value"] }).to include("", "rocket")
      expect(page.at_css("input[type=file][name='community[list_background_image]']")).to be_present

      patch business_community_path(community), params: { community: {
        name: community.name, list_color: "mint", list_icon: "rocket",
        list_background_image: image, list_background_image_position_x: "20", list_background_image_position_y: "70"
      } }
      community.reload
      expect([community.list_color, community.list_icon]).to eq %w[mint rocket]
      expect(community.list_background_image).to be_attached
      expect(community.list_background_image_object_position).to eq "20% 70%"
      expect(community.community_image.blob).to eq cover_blob
    end

    it "プロジェクト: 保存でき、背景画像を削除すると背景色だけに戻る" do
      sign_in owner
      patch business_project_path(project), params: { project: { title: project.title, list_color: "peach", list_background_image: image } }
      expect(project.reload.list_background_image).to be_attached

      get edit_business_project_path(project)
      expect(page.at_css("input[type=checkbox][name='project[remove_list_background_image]']")).to be_present

      patch business_project_path(project), params: { project: { title: project.title, remove_list_background_image: "1" } }
      project.reload
      expect(project.list_background_image).not_to be_attached
      expect(project.list_color).to eq "peach"
      expect(project.list_background_image_position_x).to be_nil
    end

    it "スレッド: 作成者は作成・編集で設定でき、「なし」で未設定に戻せる" do
      sign_in owner
      post business_project_threads_path(project), params: { project_thread: { title: "日程調整", list_color: "lemon", list_icon: "calendar" } }
      created = ProjectThread.find_by!(title: "日程調整")
      expect([created.list_color, created.list_icon]).to eq %w[lemon calendar]

      patch business_project_thread_path(project, created), params: { project_thread: { title: "日程調整", list_color: "", list_icon: "" } }
      expect([created.reload.list_color, created.list_icon]).to eq [nil, nil]
    end

    it "プリセットにない値・画像でないファイルは保存しない" do
      sign_in owner
      patch business_project_path(project), params: { project: { title: project.title, list_color: "#000000", list_icon: "<script>" } }
      expect(response).to have_http_status(:ok) # 編集画面を出し直す
      expect(project.reload.list_color).to be_nil
      expect(project.list_icon).to be_nil

      pdf = fixture_file_upload(Rails.root.join("spec/fixtures/files/business_chat/sample.pdf"), "application/pdf")
      patch business_project_path(project), params: { project: { title: project.title, list_background_image: pdf } }
      expect(response.body).to include("PNG・JPEG・GIF・WebP の画像を選んでください")
      expect(project.reload.list_background_image).not_to be_attached
    end

    it "編集権限の無い人はサーバー側で変更できない(コミュニティ・プロジェクト・他人のスレッド)" do
      sign_in member
      patch business_community_path(community), params: { community: { list_color: "rose" } }
      expect(response).to redirect_to(business_community_path(community))
      patch business_project_path(project), params: { project: { list_color: "rose" } }
      expect(response).to redirect_to(business_project_path(project))
      patch business_project_thread_path(project, thread_record), params: { project_thread: { list_color: "rose" } }
      expect(response).to redirect_to(business_project_thread_path(project, thread_record))

      expect([community.reload.list_color, project.reload.list_color, thread_record.reload.list_color]).to all(be_nil)
    end
  end

  describe "一覧の表示" do
    it "未設定なら一覧の要素にクラス・スタイルを足さない(現在の見た目のまま)" do
      thread_record
      sign_in owner
      get business_communities_path
      expect(page.at_css(".ba-community-tile")["class"]).to eq "ba-community-tile"
      expect(page.at_css(".ba-community-tile")["style"]).to be_nil
      get business_root_path
      expect(page.at_css(".ba-circle-item")["class"]).not_to include("ba-appearance")
      expect(page.at_css(".ba-project-card")["class"]).to eq "ba-project-card"
      get business_project_threads_path(project)
      expect(page.css(".ba-thread-list__item").map { |li| li["class"] }).to all(satisfy { |c| !c.include?("ba-appearance") })
      expect(page.css(".ba-thread-list__icon i.fa-comments").size).to eq page.css(".ba-thread-list__item").size
      expect(response.body).not_to include("ba-appearance-icon")
    end

    it "設定したものは、色のクラス・背景画像(位置付き)・アイコンを付けて表示する。状態・固定ピン・プライベートの印・ボタンは残る" do
      community.update!(list_color: "sky", list_icon: "megaphone")
      secret = Project.create!(community: community, customer: owner, title: "ひみつ企画", visibility: :private,
                               list_color: "lavender", list_icon: "star")
      ProjectMember.create!(project: secret, customer: owner) # ホームの一覧は参加中のプロジェクトだけ
      secret.list_background_image.attach(image)
      secret.update!(list_background_image_position_x: 10, list_background_image_position_y: 90)
      thread_record.update!(list_color: "rose", list_icon: "bulb", pinned_at: Time.current)

      sign_in owner
      get business_communities_path
      tile = page.at_css(".ba-community-tile")
      expect(tile["class"].split).to include("ba-appearance", "ba-appearance--sky")
      expect(tile.at_css(".ba-community-tile__name").text).to include("📣", "企画部")

      get business_root_path
      expect(page.at_css(".ba-circle-item")["class"].split).to include("ba-appearance--sky")
      card = page.css(".ba-project-card").find { |c| c.text.include?("ひみつ企画") }
      expect(card["class"].split).to include("ba-appearance--lavender", "ba-appearance--image")
      expect(card["style"]).to include("--ba-appearance-image: url('/rails/active_storage/", "--ba-appearance-position: 10% 90%;")
      expect(card.at_css(".ba-project-card__title").text).to include("⭐", "ひみつ企画")
      expect(card.at_css(".ba-status--private, .ba-project-card__badges").text).to include("プライベート")

      get business_project_threads_path(project)
      row = page.css(".ba-thread-list__item").find { |li| li.text.include?("デザイン相談") }
      expect(row["class"].split).to include("ba-thread-list__item--pinned", "ba-appearance--rose")
      expect(row.at_css(".ba-thread-list__icon").text.strip).to eq "💡"
      expect(row.text).to include("固定")
      expect(row.at_css("form button, form input[type=submit]")).to be_present # 固定・解除のボタン
    end

    it "スレッドの吹き出しの背景は変えない" do
      thread_record.update!(list_color: "rose")
      ProjectChat.create!(project: project, project_thread: thread_record, customer: owner, content_format: :plain, body: "こんにちは")
      sign_in owner
      get business_project_thread_path(project, thread_record)
      expect(page.css(".ba-bubble, .ba-conversation").map { |el| el["class"] }.join(" ")).not_to include("ba-appearance")
    end

    it "音楽側のコミュニティ画面には出さない" do
      music_domain = Domain.find_or_create_by!(name: "music")
      music_owner = create(:customer, domain_name: "music", onboarding_done: true)
      music_community = create(:community, name: "バンド部", owner: music_owner, domain: music_domain, list_color: "rose", list_icon: "guitar")
      CommunityCustomer.create!(community: music_community, customer: music_owner)

      sign_in music_owner
      get public_community_path(music_community)
      expect(response.body).not_to include("ba-appearance", "🎸")
    end
  end
end
