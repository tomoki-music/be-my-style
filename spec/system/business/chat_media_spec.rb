require "rails_helper"

# 動画・音声の添付を、スマホ幅と PC 幅の実ブラウザで確認する。保存先へのアップロードはテスト用のディスクに直接送られる
# (本番は S3。ファイル本体はアプリのサーバーを通らない)。データはすべて架空。
RSpec.describe "Business 動画・音声の添付(ブラウザ)", type: :system, js: true do
  include ActiveJob::TestHelper

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let(:fixtures) { Rails.root.join("spec/fixtures/files/business_media") }

  before do
    [owner, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    ProjectMember.create!(project: project, customer: member)
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def choose_files(*names)
    find(".business-composer__file-input", visible: :all).set(names.map { |name| fixtures.join(name).to_s })
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  def shot(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  it "検証が済むと、画面を開き直さなくても「確認しています」が再生欄に変わる" do
    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    choose_files("clip_moov_at_end.mov")
    expect(page).to have_css(".business-composer__file--media.is-done", wait: 15)
    click_button "送信"
    expect(page).to have_css(".business-chat-media__status", text: "確認しています", wait: 10)
    page.execute_script("window.sameDocument = true")

    perform_enqueued_jobs
    expect(page).to have_css("video.business-chat-media__player[preload='none']", wait: 15)
    expect(page).to have_no_css(".business-chat-media__status")
    expect(page.evaluate_script("window.sameDocument")).to eq true
  end

  { "スマホ" => -> { use_mobile_viewport }, "PC" => -> { use_desktop_viewport } }.each do |label, viewport|
    key = label == "スマホ" ? "sp" : "pc"

    it "#{label}: 動画と音声を選ぶと保存先へ直接アップロードし、送信後は確認中 → 検証後に再生欄(先読みしない)を出す" do
      sign_in_via_business_form(member)
      instance_exec(&viewport)
      visit business_project_thread_path(project, thread_record)

      fill_in "business-composer-project_chat", with: "撮影した動画です"
      choose_files("clip_moov_at_end.mov", "voice.m4a")
      expect(page).to have_css(".business-composer__file--media.is-done", count: 2, wait: 15)
      expect(page).to have_css(".business-composer__file--media", text: "アップロード済み")
      expect(all("input[data-business-media-signed-id]", visible: :all).size).to eq 2
      # 動画・音声はフォームのファイル欄には残さない(EC2 を通さない)。
      expect(page.evaluate_script("document.querySelector('.business-composer__file-input').files.length")).to eq 0
      expect(page).to have_no_css(".business-composer__error", visible: :visible)
      expect(horizontal_overflow).to be <= 0
      shot("media_composer_uploaded_#{key}")

      click_button "送信"
      expect(page).to have_text("撮影した動画です", wait: 10)
      expect(page).to have_css(".business-chat-media__status", text: "確認しています")
      expect(find_field("business-composer-project_chat").value).to eq ""

      perform_enqueued_jobs
      visit business_project_thread_path(project, thread_record)
      video = find("video.business-chat-media__player")
      expect(video[:preload]).to eq "none"
      expect(page).to have_css("audio.business-chat-media__player[preload='none']")
      # 再生の操作をするまで読み込まない。
      expect(page.evaluate_script("document.querySelector('video.business-chat-media__player').readyState")).to eq 0
      expect(horizontal_overflow).to be <= 0
      shot("media_thread_players_#{key}")

      page.execute_script("document.querySelector('video.business-chat-media__player').muted = true; document.querySelector('video.business-chat-media__player').play().catch(function () {});")
      Timeout.timeout(15) { sleep 0.2 until page.evaluate_script("document.querySelector('video.business-chat-media__player').readyState") >= 1 }
      expect(page.evaluate_script("Math.round(document.querySelector('video.business-chat-media__player').duration)")).to eq 2
    end
  end

  it "5分を超える動画は選んだ時点で理由を出し、アップロードしない。取り消すと保存先からも消える" do
    sign_in_via_business_form(member)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)

    fill_in "business-composer-project_chat", with: "本文は残る"
    choose_files("long_302s.mp4")
    expect(page).to have_css(".business-composer__error", text: "動画は5分以内かつ100MB以内のものを添付できます。「long_302s.mp4」は5分02秒です。", wait: 15)
    expect(BusinessMediaUpload.count).to eq 0
    shot("media_composer_too_long_sp")

    choose_files("song.mp3")
    expect(page).to have_css(".business-composer__file--media.is-done", wait: 15)
    expect(BusinessMediaUpload.count).to eq 1
    find("button[aria-label='「song.mp3」の添付を取り消す']").click
    expect(page).to have_no_css(".business-composer__file--media")
    Timeout.timeout(10) { sleep 0.1 until BusinessMediaUpload.count.zero? }
    expect(all("input[data-business-media-signed-id]", visible: :all)).to be_empty
    expect(find_field("business-composer-project_chat").value).to eq "本文は残る"
  end

  it "受付で断られたときは理由を出し、送信させない(本文は残る)" do
    allow(Business::MediaUploads::Admission).to receive(:call).and_return(
      Business::MediaUploads::Admission::Result.new(ok: false, message: "動画・音声のアップロードが24時間の上限に達しました。時間をおいてお試しください。")
    )
    sign_in_via_business_form(member)
    use_desktop_viewport
    visit business_project_thread_path(project, thread_record)

    fill_in "business-composer-project_chat", with: "送れないはず"
    choose_files("voice.m4a")
    expect(page).to have_css(".business-composer__file--media.is-failed", text: "24時間の上限に達しました", wait: 15)
    expect(page).to have_no_css("button.business-composer__file-retry") # 受付で断られたものは再試行しても同じ
    shot("media_composer_rejected_pc")

    click_button "送信"
    expect(page).to have_css(".business-composer__error", text: "アップロードできなかったファイルがあります")
    expect(ProjectChat.count).to eq 0
    expect(find_field("business-composer-project_chat").value).to eq "送れないはず"
  end

  it "保存先への送信が失敗したら理由と「再試行」を出し、再試行で送れる。その間は送信させない" do
    failures = 1
    allow_any_instance_of(ActiveStorage::DiskController).to receive(:update).and_wrap_original do |original, *args|
      if failures.positive?
        failures -= 1
        original.receiver.head :internal_server_error
      else
        original.call(*args)
      end
    end
    sign_in_via_business_form(member)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)

    fill_in "business-composer-project_chat", with: "再試行の確認"
    choose_files("clip.mp4")
    expect(page).to have_css(".business-composer__file--media.is-failed", text: "アップロードできませんでした", wait: 15)
    shot("media_composer_retry_sp")
    click_button "送信"
    expect(page).to have_css(".business-composer__error", text: "再試行するか、取り消してから送信してください")
    expect(BusinessMediaUpload.count).to eq 0 # 送れなかった分の受付は削除済み

    find("button.business-composer__file-retry").click
    expect(page).to have_css(".business-composer__file--media.is-done", wait: 15)
    click_button "送信"
    expect(page).to have_css(".business-chat-media__status", text: "確認しています", wait: 10)
    expect(ProjectChat.last.attachments.count).to eq 1
  end
end
