require "rails_helper"

# NAKAMA の動画・音声の添付(スレッド・コミュニティの会話・個別メッセージ)。
# アップロードの受付 → 保存先への直接アップロード → 投稿 → サーバー側の検証 → 閲覧権限を通した配信、と片づけ。
# 保存先へのアップロード(ブラウザから S3 への PUT)は、テストでは受付済みのファイルへ中身を書き込んで代える。
RSpec.describe "Business 動画・音声の添付", type: :request do
  include ActiveJob::TestHelper

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "メンバー", domain_name: "business", onboarding_done: true) }
  let(:outsider) { create(:customer, name: "部外者", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, name: "企画部", owner: owner, domain: business_domain) }
  let(:project) { Project.create!(community: community, customer: owner, title: "新サービス企画") }
  let(:thread_record) { ProjectThread.general_for!(project) }

  FIXTURES = Rails.root.join("spec/fixtures/files/business_media")

  before do
    [owner, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    CommunityCustomer.find_or_create_by!(community: community, customer: outsider)
    ProjectMember.create!(project: project, customer: member)
  end

  def json
    JSON.parse(response.body)
  end

  # ブラウザの ActiveStorage.DirectUpload と同じ受付の呼び出し。
  # target: 添付先(入力欄が渡す target_type / target_id)。既定はスレッド。
  def request_upload(name, byte_size: File.size(FIXTURES.join(name)), target: thread_record)
    checksum = Digest::MD5.base64digest(File.binread(FIXTURES.join(name)))
    target_params = { target_type: Business::MediaUploads::Target.param_type(target), target_id: target&.id }
    post business_media_uploads_path(target_params),
         params: { blob: { filename: name, byte_size: byte_size, checksum: checksum, content_type: "video/mp4" } }, as: :json
  end

  # 受付 → 保存先へのアップロードまで。signed_id を返す。
  def upload(name, target: thread_record)
    request_upload(name, target: target)
    expect(response).to have_http_status(:ok)
    blob = ActiveStorage::Blob.find_signed!(json["signed_id"])
    blob.upload(File.open(FIXTURES.join(name)), identify: false)
    json["signed_id"]
  end

  def post_to_thread(signed_ids, body: "動画です")
    post business_project_thread_project_chats_path(project, thread_record), params: { project_chat: { body: body, media_signed_ids: signed_ids } }
  end

  def page
    Nokogiri::HTML(response.body)
  end

  describe "アップロードの受付" do
    it "形式・容量を確かめ、署名付きのアップロード先を返す(ファイル本体は受け取らない)。自動解析は行わない" do
      sign_in member
      request_upload("clip.mp4")
      expect(response).to have_http_status(:ok)
      expect(json["direct_upload"]["url"]).to be_present
      expect(json["direct_upload"]["headers"]).to include("Content-Type" => "video/mp4")
      blob = ActiveStorage::Blob.find_signed!(json["signed_id"])
      expect(blob.metadata["analyzed"]).to be true
      expect(BusinessMediaUpload.find_by!(blob: blob)).to have_attributes(customer_id: member.id, kind: "video", status: "pending")
    end

    it "動画は専用の接頭辞の下に置き、音声は従来どおりにする。どちらも投稿・検証・取得できる" do
      sign_in member
      video = upload("clip.mp4")
      audio = upload("voice.m4a")
      video_blob = ActiveStorage::Blob.find_signed!(video)
      expect(video_blob.key).to match(%r{\Anakama/videos/[A-Za-z0-9]{24,}\z})
      expect(ActiveStorage::Blob.find_signed!(audio).key).not_to include("/")
      post_to_thread([video, audio])
      perform_enqueued_jobs
      expect(BusinessMediaUpload.all).to all(be_verified)
      expect(video_blob.download).to eq File.binread(FIXTURES.join("clip.mp4"))
    end

    it "対応外の形式・容量超過・未ログイン・NAKAMA 以外の会員は受け付けない" do
      sign_in member
      post business_media_uploads_path(target_type: "project_thread", target_id: thread_record.id),
           params: { blob: { filename: "movie.avi", byte_size: 10, checksum: "x" } }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(json["error"]).to include("添付できない形式")

      request_upload("clip.mp4", byte_size: BusinessMediaUpload::VIDEO_MAX_SIZE + 1)
      expect(json["error"]).to eq "動画は5分以内かつ100MB以内のものを添付できます。「clip.mp4」は100MBを超えています。" \
                                  "短く切るか、画質を下げて書き出してから選んでください。"
      request_upload("voice.m4a", byte_size: BusinessMediaUpload::AUDIO_MAX_SIZE + 1)
      expect(json["error"]).to include("音声は1ファイル20MBまで")
      expect(BusinessMediaUpload.count).to eq 0

      sign_out member
      request_upload("clip.mp4")
      expect(response).to have_http_status(:unauthorized).or redirect_to(new_customer_session_path)

      music_only = create(:customer, domain_name: "music")
      sign_in music_only
      request_upload("clip.mp4")
      expect(response).to have_http_status(:forbidden)
      expect(BusinessMediaUpload.count).to eq 0
    end

    it "未送信が多い・24時間の件数や容量を超えると受け付けない" do
      sign_in member
      BusinessMediaUpload::PENDING_MAX_COUNT.times { request_upload("voice.m4a") }
      request_upload("voice.m4a")
      expect(json["error"]).to include("送信していない動画・音声が多い")

      BusinessMediaUpload.where(customer: member).update_all(created_at: 2.hours.ago)
      ActiveStorage::Attachment.create!(name: "attachments", record: ProjectChat.create!(project: project, project_thread: thread_record, customer: member, body: "x"),
                                        blob: BusinessMediaUpload.first.blob)
      BusinessMediaUpload.where(customer: member).update_all(byte_size: BusinessMediaUpload::DAILY_MAX_BYTES / 10)
      request_upload("voice.m4a")
      expect(json["error"]).to include("24時間の上限")
    end

    it "送信前に取り消すと保存先からも削除する。他人のもの・投稿に使ったものは削除しない" do
      sign_in member
      signed_id = upload("clip.mp4")
      sign_in owner
      delete business_media_upload_path(signed_id)
      expect(BusinessMediaUpload.count).to eq 1

      sign_in member
      delete business_media_upload_path(signed_id)
      expect(response).to have_http_status(:no_content)
      expect(BusinessMediaUpload.count).to eq 0
      expect(ActiveStorage::Blob.count).to eq 0
    end
  end

  describe "投稿と検証" do
    it "スレッドに動画と音声を添付でき、検証が済むまでは誰にも再生させない。検証後は閲覧権限のある人にだけ配信する" do
      sign_in member
      ids = [upload("clip_moov_at_end.mov"), upload("voice.m4a")]
      expect { post_to_thread(ids) }.to have_enqueued_job(Business::MediaVerificationJob).exactly(2).times
      chat = ProjectChat.last
      expect(chat.attachments.count).to eq 2
      video = chat.attachments.find { |file| file.filename.to_s == "clip_moov_at_end.mov" }

      get business_project_thread_path(project, thread_record)
      expect(page.css(".business-chat-media__status").map(&:text).join).to include("確認しています")
      expect(page.at_css("video, audio")).to be_nil
      get business_chat_attachment_path(video)
      expect(response).to have_http_status(:not_found)

      perform_enqueued_jobs
      expect(BusinessMediaUpload.pluck(:status, :detected_format)).to contain_exactly(%w[verified mov], %w[verified m4a])
      expect(video.blob.reload.content_type).to eq "video/quicktime"

      get business_project_thread_path(project, thread_record)
      player = page.at_css("video.business-chat-media__player")
      expect(player["preload"]).to eq "none"
      expect(player["autoplay"]).to be_nil
      expect(player["src"]).to eq business_chat_attachment_path(video)
      expect(page.at_css("audio.business-chat-media__player")["preload"]).to eq "none"
      expect(page.at_css(".business-chat-media__size").text).to include("0:02")

      get business_chat_attachment_path(video)
      expect(response).to have_http_status(:redirect)
      expect(response.headers["Cache-Control"]).to include("no-store")

      sign_in owner # プロジェクトの作成者(参加者)
      get business_chat_attachment_path(video)
      expect(response).to have_http_status(:redirect)
    end

    it "閲覧権限の無い人(未参加・退出・アクセス停止・プライベートの非参加者)には配信しない" do
      sign_in member
      post_to_thread([upload("clip.mp4")])
      perform_enqueued_jobs
      video = ProjectChat.last.attachments.first

      sign_in outsider
      get business_chat_attachment_path(video)
      expect(response).to have_http_status(:not_found)

      Business::Memberships::RevokeProjectAccess.call(project: project, customer: member, suspend: true, actor: owner)
      sign_in member
      get business_chat_attachment_path(video)
      expect(response).to have_http_status(:not_found)

      secret = Project.create!(community: community, customer: owner, title: "ひみつ", visibility: :private)
      secret_thread = ProjectThread.general_for!(secret)
      ProjectMember.create!(project: secret, customer: outsider)
      sign_in outsider
      signed_id = upload("clip.mp4", target: secret_thread)
      post business_project_thread_project_chats_path(secret, secret_thread), params: { project_chat: { media_signed_ids: [signed_id] } }
      perform_enqueued_jobs
      secret_video = ProjectChat.last.attachments.first
      get business_chat_attachment_path(secret_video)
      expect(response).to have_http_status(:redirect)
      ProjectMember.where(project: secret, customer: outsider).destroy_all
      get business_chat_attachment_path(secret_video)
      expect(response).to have_http_status(:not_found)
    end

    it "5分を超える動画・壊れたファイルは拒否してファイル本体を削除し、理由は投稿者にだけ出す" do
      sign_in member
      post_to_thread([upload("long_302s.mp4"), upload("truncated.mov")])
      perform_enqueued_jobs
      uploads = BusinessMediaUpload.order(:id)
      expect(uploads.map(&:status)).to eq %w[rejected rejected]
      expect(uploads.map { |upload| upload.blob.service.exist?(upload.blob.key) }).to eq [false, false]

      get business_project_thread_path(project, thread_record)
      texts = page.css(".business-chat-media__status--rejected").map(&:text)
      expect(texts.join).to include("動画の長さが5分02秒です。動画は5分以内かつ100MB以内のものを添付できます", "ファイルは削除しました")

      sign_in owner
      get business_project_thread_path(project, thread_record)
      expect(page.css(".business-chat-media__status--rejected")).to be_empty
      get business_chat_attachment_path(ProjectChat.last.attachments.first)
      expect(response).to have_http_status(:not_found)
    end

    it "検証の状態の問い合わせ: 検証中は 204、済んだら差し替える表示を返す。閲覧権限の無い人には存在も伝えない" do
      sign_in member
      post_to_thread([upload("clip.mp4"), upload("truncated.mov")])
      video, broken = ProjectChat.last.attachments.sort_by(&:id)
      get business_project_thread_path(project, thread_record)
      expect(page.css("[data-business-media-status-url]").map { |node| node["data-business-media-status-url"] })
        .to contain_exactly(media_status_business_chat_attachment_path(video), media_status_business_chat_attachment_path(broken))
      get media_status_business_chat_attachment_path(video)
      expect(response).to have_http_status(:no_content)

      perform_enqueued_jobs
      get media_status_business_chat_attachment_path(video)
      expect(response).to have_http_status(:ok)
      expect(page.at_css("li video.business-chat-media__player")["src"]).to eq business_chat_attachment_path(video)
      get media_status_business_chat_attachment_path(broken)
      expect(page.at_css(".business-chat-media__status--rejected").text).to include("添付できませんでした")

      sign_in owner # 閲覧はできるが、ほかの人の拒否されたファイルの理由は見せない
      get media_status_business_chat_attachment_path(broken)
      expect(response).to have_http_status(:gone)
      expect(response.body).to be_blank

      sign_in outsider
      get media_status_business_chat_attachment_path(video)
      expect(response).to have_http_status(:not_found)
    end

    it "コミュニティのお知らせ・個別メッセージにも添付できる(閲覧は参加者・会話の2人だけ)" do
      # お知らせへ投稿・アップロードできるのはオーナー・運営者だけ。一般メンバーはアップロードも受け付けない。
      sign_in member
      request_upload("song.mp3", target: community)
      expect(response).to have_http_status(:forbidden)

      sign_in owner
      post business_community_community_posts_path(community), params: { community_post: { body: "共有", media_signed_ids: [upload("song.mp3", target: community)] } }
      expect(CommunityPost.last.attachments.count).to eq 1

      sign_in member
      conversation = BusinessDirectConversation.find_or_start!(owner, member)
      post business_direct_message_messages_path(conversation), params: { business_direct_message: { body: "", media_signed_ids: [upload("memo.wav", target: conversation)] } }
      dm_audio = conversation.messages.last.attachments.first
      perform_enqueued_jobs
      expect(BusinessMediaUpload.verified.count).to eq 2

      get business_chat_attachment_path(dm_audio)
      expect(response).to have_http_status(:redirect)
      sign_in outsider
      get business_chat_attachment_path(dm_audio)
      expect(response).to have_http_status(:not_found)
      get business_chat_attachment_path(CommunityPost.last.attachments.first)
      expect(response).to have_http_status(:redirect) # コミュニティの参加者
    end

    it "他人がアップロードしたもの・投稿に使用済みのもの・不明な signed_id は添付にできない" do
      sign_in owner
      others = upload("clip.mp4")
      sign_in member
      expect { post_to_thread([others]) }.not_to change(ProjectChat, :count)
      expect(flash[:alert]).to include("アップロードした動画・音声を確認できませんでした")

      mine = upload("voice.m4a")
      post_to_thread([mine])
      expect { post_to_thread([mine]) }.not_to change(ProjectChat, :count)
      expect { post_to_thread(["invalid"]) }.not_to change(ProjectChat, :count)
    end

    it "画像・資料と合わせて最大5件。動画・音声をフォームで直接送ったもの(EC2 経由)は受け付けない" do
      sign_in member
      ids = Array.new(5) { upload("voice.m4a") }
      photo = fixture_file_upload(Rails.root.join("spec/fixtures/files/business_chat/photo.png"), "image/png")
      expect {
        post business_project_thread_project_chats_path(project, thread_record),
             params: { project_chat: { body: "多すぎ", attachments: [photo], media_signed_ids: ids } }
      }.not_to change(ProjectChat, :count)
      expect(flash[:alert]).to include("5件まで")
      expect(BusinessMediaUpload.count).to eq 0 # 送信に失敗したアップロードは削除する

      direct = fixture_file_upload(FIXTURES.join("clip.mp4"), "video/mp4")
      expect {
        post business_project_thread_project_chats_path(project, thread_record), params: { project_chat: { attachments: [direct] } }
      }.not_to change(ProjectChat, :count)
      expect(flash[:alert]).to include("添付ボタンから選び直してください")
    end

    it "1投稿の合計容量の上限(200MB)を超えると保存しない" do
      sign_in member
      ids = [upload("clip.mp4"), upload("clip_moov_at_end.mov"), upload("voice.m4a")]
      # 動画2本(99MB ずつ)と音声1本(10MB)= 208MB とみなす。
      blob_ids = BusinessMediaUpload.order(:id).pluck(:blob_id)
      ActiveStorage::Blob.where(id: blob_ids.first(2)).update_all(byte_size: 99.megabytes)
      ActiveStorage::Blob.where(id: blob_ids.last).update_all(byte_size: 10.megabytes)
      expect { post_to_thread(ids) }.not_to change(ProjectChat, :count)
      expect(flash[:alert]).to include("合計200MBまで")
    end
  end

  describe "添付先への投稿権限" do
    it "受付の時点で、添付先へ投稿できない人(未参加・停止・存在しない・宛先なし・他人の会話)には署名付き URL を発行しない" do
      sign_in outsider # コミュニティには参加しているが、プロジェクトには未参加
      request_upload("clip.mp4")
      expect(response).to have_http_status(:forbidden)
      expect(json["error"]).to include("この場所には動画・音声を添付できません")

      sign_in member
      post business_media_uploads_path(target_type: "project_thread", target_id: 0),
           params: { blob: { filename: "clip.mp4", byte_size: 10, checksum: "x" } }, as: :json
      expect(response).to have_http_status(:forbidden)
      post business_media_uploads_path, params: { blob: { filename: "clip.mp4", byte_size: 10, checksum: "x" } }, as: :json
      expect(response).to have_http_status(:forbidden)

      conversation = BusinessDirectConversation.find_or_start!(owner, member)
      sign_in outsider
      request_upload("memo.wav", target: conversation)
      expect(response).to have_http_status(:forbidden)

      Business::Memberships::RevokeProjectAccess.call(project: project, customer: member, suspend: true, actor: owner)
      sign_in member
      request_upload("clip.mp4")
      expect(response).to have_http_status(:forbidden)
      expect(BusinessMediaUpload.count).to eq 0
    end

    it "別の添付先に向けてアップロードしたものは、投稿に使えない(送信した側の確保分だけを削除する)" do
      sign_in owner
      for_community = upload("song.mp3", target: community)
      expect { post_to_thread([for_community]) }.not_to change(ProjectChat, :count)
      expect(flash[:alert]).to include("アップロードした動画・音声を確認できませんでした")
      expect(BusinessMediaUpload.count).to eq 1 # 確保していないので削除しない

      post business_community_community_posts_path(community), params: { community_post: { body: "共有", media_signed_ids: [for_community] } }
      expect(CommunityPost.last.attachments.count).to eq 1
    end

    it "投稿の時点で添付先へ投稿できなくなっていれば保存しない" do
      sign_in member
      signed_id = upload("clip.mp4")
      Business::Memberships::RevokeProjectAccess.call(project: project, customer: member, suspend: true, actor: owner)
      expect { post_to_thread([signed_id]) }.not_to change(ProjectChat, :count)
    end

    it "モデルでも、投稿者本人が同じ宛先に向けてアップロードしたものだけを受け付ける" do
      sign_in owner
      others = ActiveStorage::Blob.find_signed!(upload("clip.mp4"))
      chat = ProjectChat.new(project: project, project_thread: thread_record, customer: member, body: "x", attachments: [others])
      expect(chat).not_to be_valid
      expect(chat.errors[:base].join).to include("添付ボタンから選び直してください")
    end
  end

  describe "検証前のファイルの取得経路" do
    it "Active Storage 標準の配信 URL(redirect・proxy・representation)では、検証の前後とも動画・音声を配信しない" do
      sign_in member
      signed_id = upload("clip.mp4")
      blob = ActiveStorage::Blob.find_signed!(signed_id)
      paths = [
        rails_service_blob_path(signed_id, blob.filename),
        rails_service_blob_proxy_path(signed_id, blob.filename),
        "/rails/active_storage/blobs/#{signed_id}/#{blob.filename}",
        "/rails/active_storage/representations/redirect/#{signed_id}/x/#{blob.filename}"
      ]
      paths.each do |path|
        get path
        expect(response).to have_http_status(:not_found), path
      end

      post_to_thread([signed_id])
      perform_enqueued_jobs
      expect(BusinessMediaUpload.last).to be_verified
      paths.first(3).each do |path|
        get path
        expect(response).to have_http_status(:not_found), path
      end

      # 動画・音声以外(従来の Active Storage の利用)は今までどおり。
      other = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("hello"), filename: "note.txt")
      get rails_service_blob_path(other.signed_id, other.filename)
      expect(response).to have_http_status(:redirect)
    end
  end

  describe "削除が投稿済みのファイルに及ばないこと" do
    it "送信の失敗で削除するのは、その送信で確保したものだけ(他の投稿に付いたファイルは残す)" do
      sign_in member
      used = upload("clip.mp4")
      post_to_thread([used])
      used_blob = ActiveStorage::Blob.find_signed!(used)

      fresh = upload("voice.m4a")
      expect { post_to_thread([used, fresh]) }.not_to change(ProjectChat, :count)
      expect(used_blob.reload.service.exist?(used_blob.key)).to be true
      expect(ProjectChat.last.attachments.first.blob).to eq used_blob
      expect(ActiveStorage::Blob.find_signed(fresh)).to be_nil
    end

    it "添付のために確保されているものは、取り消し・別の送信・片づけのどれでも削除・二重添付しない" do
      sign_in member
      signed_id = upload("clip.mp4")
      upload_record = BusinessMediaUpload.last
      upload_record.update_columns(claimed_at: Time.current, created_at: 2.days.ago) # 別の送信が添付している最中

      delete business_media_upload_path(signed_id)
      expect(BusinessMediaUpload.exists?(upload_record.id)).to be true

      expect { post_to_thread([signed_id]) }.not_to change(ProjectChat, :count)
      expect(BusinessMediaUpload.exists?(upload_record.id)).to be true

      expect(Business::MediaUploads::Cleanup.call[:purged_unattached]).to eq 0
      expect(BusinessMediaUpload.exists?(upload_record.id)).to be true

      # 確保から時間が経っても添付になっていなければ、送信が途中で失敗したとみなして片づける。
      upload_record.update_columns(claimed_at: (BusinessMediaUpload::CLAIM_TTL + 1.minute).ago)
      expect(Business::MediaUploads::Cleanup.call[:purged_unattached]).to eq 1
    end

    it "検証で拒否したときに削除するのは、そのファイルだけ" do
      sign_in member
      post_to_thread([upload("clip.mp4")])
      post_to_thread([upload("truncated.mov")])
      perform_enqueued_jobs
      good, bad = BusinessMediaUpload.order(:id).to_a
      expect([good.status, bad.status]).to eq %w[verified rejected]
      expect(good.blob.service.exist?(good.blob.key)).to be true
      expect(bad.blob.service.exist?(bad.blob.key)).to be false

      bad.update_columns(updated_at: 31.days.ago)
      Business::MediaUploads::Cleanup.call
      expect(good.blob.reload.service.exist?(good.blob.key)).to be true
      expect(ProjectChat.order(:id).first.attachments.count).to eq 1
    end

    it "保存先の不調で検証が何度も失敗したものは、回数の上限で拒否する(片づけで積み直し続けない)" do
      sign_in member
      post_to_thread([upload("clip.mp4")])
      upload_record = BusinessMediaUpload.last
      allow(Business::MediaUploads::Inspector).to receive(:call).and_raise(Errno::ECONNRESET) # 保存先につながらない

      BusinessMediaUpload::MAX_VERIFICATION_ATTEMPTS.times { Business::MediaUploads::Verify.call(upload_record.reload) }
      expect(upload_record.reload).to have_attributes(status: "pending", verification_attempts: BusinessMediaUpload::MAX_VERIFICATION_ATTEMPTS)

      Business::MediaUploads::Verify.call(upload_record.reload)
      expect(upload_record.reload).to be_rejected
      expect(upload_record.rejection_reason).to include("確認できませんでした")
    end
  end

  describe "片づけ" do
    it "投稿されないまま24時間を過ぎたアップロードを削除し、検証の終わっていない添付は検証し直し、30日を過ぎた拒否の添付を外す" do
      sign_in member
      stale = upload("clip.mp4")
      post_to_thread([upload("clip_moov_at_end.mov")])
      clear_enqueued_jobs # 検証のジョブが実行されなかった(再起動など)
      post_to_thread([upload("long_302s.mp4")])
      perform_enqueued_jobs
      BusinessMediaUpload.update_all(created_at: 2.days.ago)
      BusinessMediaUpload.rejected.update_all(updated_at: 31.days.ago)

      result = Business::MediaUploads::Cleanup.call
      expect(result).to eq(purged_unattached: 1, verified: 1, removed_rejected: 1)
      expect(ActiveStorage::Blob.find_signed(stale)).to be_nil
      expect(BusinessMediaUpload.pluck(:status)).to eq ["verified"]
      expect(ProjectChat.order(:id).last.attachments).to be_empty
    end
  end
end
