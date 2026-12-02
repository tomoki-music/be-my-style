require "rails_helper"

# 動画・音声の実際の形式と長さを、保存先から必要な範囲だけを読んで確かめる。拡張子・申告は使わない。
# テスト用のファイルは spec/fixtures/files/business_media(ffmpeg で作った数KBの架空の映像・音声)。
RSpec.describe Business::MediaUploads::Inspector do
  def blob_for(name)
    ActiveStorage::Blob.create_and_upload!(io: File.open(Rails.root.join("spec/fixtures/files/business_media", name)), filename: name)
  end

  def inspect_file(name, kind)
    described_class.call(blob_for(name), kind: kind)
  end

  describe "動画" do
    {
      "clip.mp4" => "mp4",
      "clip_moov_at_end.mov" => "mov",     # 目次(moov)がファイルの最後にある(iPhone などの撮影直後の形)
      "iphone_hevc.mov" => "mov"           # HEVC(H.265)・hvc1(iPhone の「高効率」)
    }.each do |name, format|
      it "#{name}: 形式(#{format})と長さを読み取って受け付ける" do
        result = inspect_file(name, :video)
        expect(result).to be_ok
        expect(result.format).to eq format
        expect(result.duration).to eq 2
      end
    end

    it "5分以内(4分59秒)は受け付け、5分を超える(5分02秒)ものは理由付きで拒否する" do
      expect(inspect_file("long_299s.mp4", :video)).to have_attributes(ok: true, duration: 299)
      result = inspect_file("long_302s.mp4", :video)
      expect(result).not_to be_ok
      expect(result.reason).to eq "動画の長さが5分02秒です。動画は5分以内かつ100MB以内のものを添付できます"
    end

    it "映像の無い MP4・壊れたファイル(途中まで)・中身が画像のファイルを拒否する" do
      expect(inspect_file("audio_only.mp4", :video).reason).to eq "映像が含まれていません"
      expect(inspect_file("truncated.mov", :video).reason).to eq "ファイルが壊れているため、確認できませんでした"
      expect(inspect_file("disguised_video.mp4", :video).reason).to include("対応していない動画の形式です")
    end

    it "保存先にファイルが無い(アップロードしていない)ものを拒否する" do
      blob = ActiveStorage::Blob.create_before_direct_upload!(filename: "never.mp4", byte_size: 100, checksum: "x", content_type: "video/mp4")
      expect(described_class.call(blob, kind: :video).reason).to eq "アップロードが完了していません"
    end

    it "ファイル全体は読まず、必要な範囲だけを読む" do
      blob = blob_for("long_302s.mp4")
      ranges = []
      allow(blob.service).to receive(:download_chunk).and_wrap_original do |original, key, range|
        ranges << range
        original.call(key, range)
      end
      expect(blob.service).not_to receive(:download)
      described_class.call(blob, kind: :video)
      expect(ranges.sum(&:size)).to be < blob.byte_size
    end
  end

  describe "読み取りの上限" do
    it "通常のファイルは、読み取りの総量・リクエスト回数とも上限よりずっと少ない" do
      inspector = described_class.new(blob_for("clip_moov_at_end.mov"), :video)
      expect(inspector.call).to be_ok
      expect(inspector.requests).to be <= 10
      expect(inspector.read_bytes).to be < 64.kilobytes
    end

    it "リクエスト回数・読み取りの総量・時間のどれかが上限を超えたら、それ以上読まずに拒否する" do
      { MAX_REQUESTS: 2, MAX_READ_BYTES: 100 }.each do |name, value|
        stub_const("#{described_class}::#{name}", value)
        blob = blob_for("clip_moov_at_end.mov")
        calls = 0
        allow(blob.service).to receive(:download_chunk).and_wrap_original { |original, *args| calls += 1; original.call(*args) }
        expect(described_class.call(blob, kind: :video).reason).to eq described_class::LIMIT_REASON
        expect(calls).to be <= 2
      end
    end

    it "時間の上限を超えたら拒否する" do
      stub_const("#{described_class}::TIME_LIMIT", -1)
      expect(inspect_file("clip.mp4", :video).reason).to eq described_class::LIMIT_REASON
    end
  end

  describe "音声" do
    it "M4A・MP3・WAV を受け付ける(長さの制限は無い)" do
      expect(inspect_file("voice.m4a", :audio)).to have_attributes(ok: true, format: "m4a", duration: 2)
      expect(inspect_file("song.mp3", :audio)).to have_attributes(ok: true, format: "mp3")
      expect(inspect_file("memo.wav", :audio)).to have_attributes(ok: true, format: "wav")
    end

    it "ID3 タグだけの偽装・映像を含むファイル・画像を拒否する" do
      expect(inspect_file("fake_id3.mp3", :audio).reason).to include("対応していない音声の形式です")
      expect(inspect_file("clip.mp4", :audio).reason).to eq "映像を含むファイルは動画として添付してください"
      expect(inspect_file("disguised_video.mp4", :audio)).not_to be_ok
    end
  end
end
