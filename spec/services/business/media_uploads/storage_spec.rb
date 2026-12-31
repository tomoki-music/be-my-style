require "rails_helper"
require "rake"
require "active_storage/service/disk_service"

# 保存している動画の集計(StorageReport)と、保存先との照合(StorageAudit)。どちらも読み取りだけ。
RSpec.describe "NAKAMA の動画の保存管理" do
  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain) }
  let(:other_community) { create(:community, owner: owner, domain: business_domain) }
  let(:thread_record) { ProjectThread.general_for!(Project.create!(community: community, customer: owner, title: "企画")) }

  # ほかのテストのファイルと混ざらないよう、このテストだけの置き場所を使う。
  around do |example|
    Dir.mktmpdir do |root|
      @storage = ActiveStorage::Service::DiskService.new(root: root)
      example.run
    end
  end

  before do
    allow(ActiveStorage::Blob).to receive(:service).and_return(@storage)
    allow_any_instance_of(ActiveStorage::Blob).to receive(:service).and_return(@storage)
  end

  def upload(target, byte_size: 10, kind: :video, status: :verified, key: BusinessMediaUpload.storage_key_for(kind), attach: true, stored: true)
    blob = ActiveStorage::Blob.create!(key: key, filename: "clip.mp4", byte_size: byte_size, checksum: "x", content_type: "video/mp4", service_name: "test")
    store(blob.key) if stored
    record = BusinessMediaUpload.create!(blob: blob, customer: owner, kind: kind, status: status, byte_size: byte_size, target: target, created_at: 1.day.ago)
    ActiveStorage::Attachment.insert_all!([{ name: "attachments", record_type: "ProjectChat", record_id: blob.id, blob_id: blob.id, created_at: Time.current }]) if attach
    record
  end

  def store(key, age: 1.day)
    @storage.upload(key, StringIO.new("0123456789"))
    File.utime(age.ago.to_time, age.ago.to_time, @storage.path_for(key))
  end

  def snapshot
    files = Dir.glob(File.join(@storage.root, "**/*")).select { |path| File.file?(path) }.sort
    [files, BusinessMediaUpload.order(:id).map(&:attributes), ActiveStorage::Blob.count, ActiveStorage::Attachment.count]
  end

  describe Business::MediaUploads::StorageReport do
    it "全体・コミュニティ別に数え、スレッドは所属コミュニティへ、個別メッセージ・宛先不明は別に数える。拒否・音声は数えない" do
      conversation = BusinessDirectConversation.find_or_start!(owner, member)
      upload(community, byte_size: 100)
      upload(thread_record, byte_size: 30)
      upload(other_community, byte_size: 500, status: :pending)
      upload(conversation, byte_size: 7)
      upload(thread_record, byte_size: 9).update_columns(target_id: 0)
      upload(community, byte_size: 1000, status: :rejected)
      upload(community, byte_size: 2000, kind: :audio)

      report = described_class.call
      expect(report.total.to_a).to eq [5, 646]
      expect(report.communities.transform_values(&:to_a).to_a).to eq [[other_community.id, [1, 500]], [community.id, [2, 130]]]
      expect(report.direct_messages.to_a).to eq [1, 7]
      expect(report.unknown.to_a).to eq [1, 9]
      expect(report.warnings).to be_empty
    end

    it "目安(全体20GB・1コミュニティ5GB)を超えたときだけ警告する" do
      upload(community, byte_size: 5.gigabytes)
      expect(described_class.call.warnings).to be_empty
      upload(community, byte_size: 1)
      expect(described_class.call.warnings).to match [a_string_including("community_id=#{community.id}", "目安 5GB")]
      upload(other_community, byte_size: 15.gigabytes)
      expect(described_class.call.warnings).to match [
        a_string_including("全体", "目安 20GB"),
        a_string_including("community_id=#{other_community.id} "), a_string_including("community_id=#{community.id} ")
      ]
    end

    it "動画がなくても集計できる" do
      expect(described_class.call.total.to_a).to eq [0, 0]
    end
  end

  describe Business::MediaUploads::StorageAudit do
    it "記録のないファイル・拒否後の残り・本体のない添付を見つけ、何も変更しない" do
      upload(community)
      store("nakama/videos/orphan")
      store("nakama/videos/uploading", age: 1.minute) # 途中のものは数えない
      rejected = upload(community, status: :rejected)
      upload(community, status: :rejected, stored: false)
      missing = upload(community, stored: false)
      upload(community, stored: false, attach: false) # 送信していない・取り消したもの
      upload(community, key: "legacykey", stored: false)

      before = snapshot
      result = described_class.call
      expect([result.objects, result.bytes]).to eq [4, 40]
      expect(result.orphans.map(&:key)).to eq ["nakama/videos/orphan"]
      expect(result.rejected_remains.map(&:key)).to eq [rejected.blob.key]
      expect(result.missing).to eq [missing.blob.key]
      expect(result.unprefixed).to eq 1
      expect(snapshot).to eq before
    end

    it "S3 では接頭辞の下の一覧と存在の確認だけを行う" do
      object = double("object", key: "nakama/videos/orphan", size: 5, last_modified: 1.day.ago)
      bucket = double("bucket")
      expect(bucket).to receive(:objects).with(prefix: "nakama/videos/").and_return([object])
      allow(ActiveStorage::Blob).to receive(:service).and_return(double("S3Service", bucket: bucket, exist?: true))
      expect(described_class.call.orphans.map(&:key)).to eq ["nakama/videos/orphan"]
    end
  end

  describe "rails business_media:*" do
    before { Rails.application.load_tasks unless Rake::Task.task_defined?("business_media:storage_report") }

    def output_of(name, *args)
      original = $stdout
      $stdout = StringIO.new
      task = Rake::Task["business_media:#{name}"]
      task.reenable
      task.invoke(*args)
      $stdout.string
    ensure
      $stdout = original
    end

    it "storage_report と storage_audit は件数・容量だけを出し、キーは keys を付けたときだけ出す" do
      upload(community)
      store("nakama/videos/orphan")
      expect(output_of("storage_report")).to include("total: count=1 bytes=10", "community_id=#{community.id}: count=1", "警告なし")
      expect(output_of("storage_audit")).to include("orphans(DB に記録なし): count=1").and exclude("nakama/videos/orphan")
      expect(output_of("storage_audit", "keys")).to include("orphan nakama/videos/orphan")
    end

    it "一覧を取る権限がないときは、例外の種類だけを出して失敗で終わる" do
      allow(Business::MediaUploads::StorageAudit).to receive(:call).and_raise(IOError, "secret-detail")
      expect { output_of("storage_audit") }.to raise_error(SystemExit) { |error|
        expect(error.status).to eq 1
        expect(error.message).to include("IOError", "s3:ListBucket")
        expect(error.message).not_to include("secret-detail")
      }.and output.to_stderr
    end

    it "片づけのログにも、目安を超えている間だけ警告を出す" do
      upload(community, byte_size: 5.gigabytes)
      expect(output_of("cleanup")).not_to include("警告")
      upload(community, byte_size: 1)
      expect(output_of("cleanup")).to include("[business_media:storage] 警告: community_id=#{community.id}")
    end
  end
end

RSpec::Matchers.define_negated_matcher :exclude, :include
