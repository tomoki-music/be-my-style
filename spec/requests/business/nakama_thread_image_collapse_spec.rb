require "rails_helper"

# NAKAMA: プロジェクトのカバー常時表示・スレッドのイメージ画像・スレッド一覧とメンバーの折りたたみ。
RSpec.describe "Business スレッドのイメージ画像と一覧・メンバーの折りたたみ", type: :request do
  let(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", confirm_mail: true) }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画", description: "概要の本文です") }
  let(:member) { create(:customer, name: "山田メンバー", domain_name: "business", confirm_mail: true) }
  let(:other_member) { create(:customer, name: "佐藤メンバー", domain_name: "business", confirm_mail: true) }
  let(:outsider) { create(:customer, name: "コミュ参加者", domain_name: "business", confirm_mail: true) }
  let(:image) { Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/image_position/wide.png"), "image/png") }

  def page
    Nokogiri::HTML(response.body)
  end

  def join_project(customer)
    CommunityCustomer.find_or_create_by!(community: community, customer: customer)
    ProjectMember.find_or_create_by!(project: project, customer: customer)
  end

  def attach_thread_image(thread)
    thread.list_background_image.attach(io: File.open(Rails.root.join("spec/fixtures/files/image_position/wide.png")), filename: "wide.png", content_type: "image/png")
  end

  before do
    CommunityCustomer.find_or_create_by!(community: community, customer: owner)
    join_project(member)
    join_project(other_member)
    CommunityCustomer.find_or_create_by!(community: community, customer: outsider)
  end

  describe "① プロジェクトのカバー画像" do
    it "設定されていれば details の外に表示位置付きで常に出し、ほかの情報は閉じた details の中のまま" do
      project.project_image.attach(io: File.open(Rails.root.join("spec/fixtures/files/image_position/wide.png")), filename: "wide.png", content_type: "image/png")
      project.update!(project_image_position_x: 30, project_image_position_y: 60)
      sign_in member
      get business_project_path(project)

      head = page.at_css(".ba-project-head")
      cover = head.at_css(".ba-project-head__cover img.ba-profile__cover-image")
      expect(cover).to be_present
      expect(cover.ancestors("details")).to be_empty
      expect(cover["style"]).to include("object-position: 30% 60%")
      expect(head.at_css("details#project-details .ba-profile__cover")).to be_nil
      expect(head.at_css("details#project-details").has_attribute?("open")).to be false
      expect(head.at_css("details#project-details").text).to include("概要の本文です")
    end

    it "未参加者にもカバーとタイトルを出し、参加ボタンは折りたたまない" do
      project.project_image.attach(io: File.open(Rails.root.join("spec/fixtures/files/image_position/wide.png")), filename: "wide.png", content_type: "image/png")
      sign_in outsider
      get business_project_path(project)

      expect(page.at_css(".ba-project-head__cover img")).to be_present
      expect(page.at_css(".ba-project-head > .ba-profile__body > .ba-join")).to be_present
    end
  end

  describe "③ スレッドのイメージ画像" do
    let(:thread_record) { ProjectThread.create!(project: project, customer: member, title: "デザイン相談", description: "ロゴの話") }

    it "作成画面ではイメージ画像の欄を出し、一覧の背景画像の欄は出さない(同じ添付を使う)" do
      sign_in owner
      get new_business_project_thread_path(project)

      expect(response.body).to include("イメージ画像")
      expect(page.css("input[type=file][name='project_thread[list_background_image]']").size).to eq 1
      expect(response.body).not_to include("背景画像を削除する")
    end

    it "作成者は登録・位置調整・削除ができ、未設定に戻ると画像枠を出さない" do
      sign_in member
      patch business_project_thread_path(project, thread_record), params: { project_thread: {
        title: thread_record.title, list_background_image: image,
        list_background_image_position_x: "20", list_background_image_position_y: "70"
      } }
      expect(response).to redirect_to(business_project_thread_path(project, thread_record))
      expect(thread_record.reload.list_background_image).to be_attached

      get business_project_thread_path(project, thread_record)
      img = page.at_css(".ba-thread-header__image img")
      expect(img["style"]).to include("object-position: 20% 70%")

      get edit_business_project_thread_path(project, thread_record)
      expect(page.at_css("input[type=checkbox][name='project_thread[remove_list_background_image]']")).to be_present

      patch business_project_thread_path(project, thread_record), params: { project_thread: { title: thread_record.title, remove_list_background_image: "1" } }
      perform_enqueued_jobs
      expect(thread_record.reload.list_background_image).not_to be_attached
      get business_project_thread_path(project, thread_record)
      expect(page.at_css(".ba-thread-header__image")).to be_nil
    end

    it "編集権限の無い参加者は画像を変更できない(既存のスレッド編集権限に従う)" do
      sign_in other_member
      patch business_project_thread_path(project, thread_record), params: { project_thread: { title: thread_record.title, list_background_image: image } }
      expect(thread_record.reload.list_background_image).not_to be_attached
    end

    it "一覧では背景に敷かずサムネイルで出し、未設定のスレッドは従来どおりアイコン" do
      attach_thread_image(thread_record)
      thread_record.update!(list_color: "rose")
      ProjectThread.create!(project: project, customer: member, title: "画像なし")
      sign_in member

      [business_project_threads_path(project), business_project_path(project)].each do |path|
        get path
        row = page.css(".ba-thread-list__item").find { |li| li.text.include?("デザイン相談") }
        expect(row["class"]).not_to include("ba-appearance--image")
        expect(row["style"].to_s).not_to include("--ba-appearance-image")
        expect(row["class"]).to include("ba-appearance--rose")
        expect(row.at_css(".ba-thread-list__link .ba-thread-list__thumb img")).to be_present
        plain = page.css(".ba-thread-list__item").find { |li| li.text.include?("画像なし") }
        expect(plain.at_css(".ba-thread-list__thumb")).to be_nil
        expect(plain.at_css(".ba-thread-list__icon")).to be_present
      end
    end
  end

  describe "④ スレッド一覧の折りたたみ" do
    it "タイトルはスレッドへのリンク、説明・作成者・日時は詳細ボタンが開閉する hidden の領域に入れる" do
      thread = ProjectThread.create!(project: project, customer: member, title: "日程調整", description: "来週の予定", pinned_at: Time.current)
      sign_in member

      [business_project_threads_path(project), business_project_path(project)].each do |path|
        get path
        row = page.css(".ba-thread-list__item").find { |li| li.text.include?("日程調整") }
        link = row.at_css("a.ba-thread-list__link")
        expect(link["href"]).to eq business_project_thread_path(project, thread)
        expect(link.text).to include("日程調整", "固定")
        expect(link.text).not_to include("来週の予定", "作成：")

        button = row.at_css("button[data-ba-disclosure]")
        expect(button["type"]).to eq "button"
        expect(button["aria-expanded"]).to eq "false"
        expect(button.ancestors("a")).to be_empty
        details = row.at_css("##{button['aria-controls']}")
        expect(details.has_attribute?("hidden")).to be true
        expect(details.text).to include("来週の予定", "作成：山田メンバー", "最終更新", "投稿0件")
      end
    end
  end

  describe "⑤ メンバー表示の折りたたみ" do
    it "「メンバー ○人」と詳細ボタンだけを先に出し、一覧は hidden。件数と一覧の人数を一致させる" do
      sign_in member
      get business_project_path(project)

      section = page.at_css("section#members")
      count = section.at_css("#project-members-title .ba-count").text
      button = section.at_css("button[data-ba-disclosure]")
      expect(button["aria-controls"]).to eq "project-member-list"
      list = section.at_css("#project-member-list")
      expect(list.has_attribute?("hidden")).to be true
      names = list.css(".ba-person__name").map(&:text)
      expect(names).to contain_exactly("山田メンバー", "佐藤メンバー")
      expect(count).to eq "#{names.size}人"
    end

    it "アクセス停止した人は件数にも一覧にも出さず、未参加者にはメンバー欄を出さない" do
      Business::Memberships::RevokeProjectAccess.call(project: project, customer: other_member, suspend: true, actor: owner)
      sign_in member
      get business_project_path(project)
      names = page.css("#project-member-list .ba-person__name").map(&:text)
      expect(names).not_to include("佐藤メンバー")
      expect(page.at_css("#project-members-title .ba-count").text).to eq "#{names.size}人"

      sign_in outsider
      get business_project_path(project)
      expect(page.at_css("section#members")).to be_nil
    end

    it "メンバー管理画面は折りたたまない" do
      sign_in owner
      get members_business_project_path(project)
      expect(page.css("button[data-ba-disclosure]")).to be_empty
    end
  end
end
