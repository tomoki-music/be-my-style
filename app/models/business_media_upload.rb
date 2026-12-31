# NAKAMA の動画・音声の添付(ブラウザから S3 へ直接アップロードしたファイル)1件の記録と、その制限。
#
# 流れ:
#   1. Business::MediaUploadsController#create が、形式(拡張子)・容量・アップロードの件数と合計容量を確かめてから、
#      S3 への直接アップロード用の署名付き URL を発行する(ファイル本体は EC2 を通らない)
#   2. 投稿の送信時に、本人がアップロードした未使用のファイルだけを添付にする(BusinessChatSubmission)
#   3. 投稿の保存後、Business::MediaVerificationJob が S3 から先頭・必要な部分だけを読み、実際の形式と動画の長さを確かめる
#   4. 検証が済むまでは誰にも再生・取得させない。拒否したファイルは本体を削除する
#   5. 送信されなかった・取り消された・拒否されたファイルは Business::MediaUploads::Cleanup が片づける
class BusinessMediaUpload < ApplicationRecord
  VIDEO_MAX_SIZE = 100.megabytes
  # VIDEO_MAX_SIZE を超える動画は、この容量まで、選んだ人の端末の中で圧縮してから添付できる
  # (business/video_compressor.js。元の動画は送らない。サーバーが受け付けるのは圧縮後の VIDEO_MAX_SIZE まで)。
  VIDEO_SOURCE_MAX_SIZE = 1000.megabytes
  # 端末の表示の丸めで「1000MB」と見える動画(1000.5MB 未満)まで受け付ける幅。
  VIDEO_SOURCE_SIZE_TOLERANCE = 512.kilobytes - 1
  VIDEO_COMPRESS_TARGET_SIZE = 90.megabytes
  VIDEO_MAX_DURATION = 300 # 秒(5分)
  # 端末の記録の丸め(5分ちょうどの撮影が 300.0x 秒になる)を許す幅。
  VIDEO_DURATION_TOLERANCE = 0.5
  AUDIO_MAX_SIZE = 20.megabytes
  # 1投稿の添付(画像・資料・動画・音声)の合計容量。
  POST_TOTAL_MAX_SIZE = 200.megabytes

  # 検証を試みる回数の上限(保存先の不調などで失敗し続けるものは、片づけの処理で何度も積み直さず拒否する)。
  MAX_VERIFICATION_ATTEMPTS = 5
  # 投稿への添付のために確保したまま、この時間を過ぎても添付になっていないものは、送信が途中で失敗したとみなす。
  CLAIM_TTL = 1.hour
  # アップロードを受け付ける添付先(投稿の宛先)の種類。
  TARGET_TYPES = %w[Community ProjectThread BusinessDirectConversation].freeze
  # 動画の保存先での置き場所。ほかのファイルと分けて、残っている量を保存先の側からも確かめられるようにする
  # (Business::MediaUploads::StorageAudit)。これより前に投稿された動画は移動しない(接頭辞のないまま残る)。
  VIDEO_KEY_PREFIX = "nakama/videos/".freeze

  # 1人あたりのアップロードの制限(大きなファイルの連続アップロードを防ぐ)。
  PENDING_MAX_COUNT = 10           # まだ投稿に使っていないアップロード
  DAILY_MAX_COUNT = 30             # 24時間のアップロード件数
  DAILY_MAX_BYTES = 1.gigabyte     # 24時間のアップロード容量

  # 拡張子 => [種類, ブラウザ・端末が申告する content_type として受け付けるもの, 正規の content_type]。
  # 最終的な形式は検証(Business::MediaUploads::Inspector)でファイルの中身から判定する。
  FORMATS = {
    "mp4" => { kind: :video, content_types: %w[video/mp4 application/mp4], canonical: "video/mp4" },
    "mov" => { kind: :video, content_types: %w[video/quicktime], canonical: "video/quicktime" },
    "m4v" => { kind: :video, content_types: %w[video/mp4 video/x-m4v], canonical: "video/mp4" },
    "m4a" => { kind: :audio, content_types: %w[audio/mp4 audio/x-m4a audio/m4a audio/aac], canonical: "audio/mp4" },
    "mp3" => { kind: :audio, content_types: %w[audio/mpeg audio/mp3 audio/x-mp3 audio/mpeg3], canonical: "audio/mpeg" },
    "wav" => { kind: :audio, content_types: %w[audio/wav audio/x-wav audio/wave audio/vnd.wave], canonical: "audio/wav" }
  }.freeze

  enum kind: { video: 0, audio: 1 }
  enum status: { pending: 0, verified: 1, rejected: 2 }

  belongs_to :blob, class_name: "ActiveStorage::Blob"
  belongs_to :customer
  belongs_to :target, polymorphic: true

  validates :target_type, inclusion: { in: TARGET_TYPES }

  scope :recent, -> { where("business_media_uploads.created_at > ?", 24.hours.ago) }

  def self.format_for(filename)
    FORMATS[ActiveStorage::Filename.new(filename.to_s).extension_without_delimiter.to_s.downcase]
  end

  def self.media_filename?(filename)
    format_for(filename).present?
  end

  # 保存先でのファイルの名前。nil なら Active Storage が決める(音声は従来どおり)。
  def self.storage_key_for(kind)
    "#{VIDEO_KEY_PREFIX}#{ActiveStorage::Blob.generate_unique_secure_token}" if kind.to_s == "video"
  end

  def self.max_size_for(kind)
    kind.to_s == "video" ? VIDEO_MAX_SIZE : AUDIO_MAX_SIZE
  end

  def self.accept_attribute
    FORMATS.keys.map { |ext| ".#{ext}" }.join(",")
  end

  def self.allowed_types_description
    "動画(MP4・MOV)、音声(M4A・MP3・WAV)"
  end

  # 動画の制限の案内。容量・長さのどちらで断ったときも、両方の条件を出す。
  def self.video_limit_sentence
    "動画は#{VIDEO_MAX_DURATION / 60}分以内かつ#{VIDEO_MAX_SIZE / 1.megabyte}MB以内のものを添付できます"
  end

  # 画面の案内(制限に合わないときだけ出す)。
  def self.limits_description
    "動画は#{VIDEO_MAX_DURATION / 60}分以内・#{VIDEO_MAX_SIZE / 1.megabyte}MBまで（超える場合も#{VIDEO_SOURCE_MAX_SIZE / 1.megabyte}MBまでなら、対応する端末で画質を下げて添付できます）、音声は#{AUDIO_MAX_SIZE / 1.megabyte}MBまで"
  end

  # まだ投稿に使っていない(添付になっていない)アップロード。
  def self.unattached
    where.not(blob_id: ActiveStorage::Attachment.select(:blob_id))
  end

  # 添付・取り消し・片づけの削除で、まだ誰も確保していない(または確保が古くなった)ものだけを確保する。
  # 同時に来た2つの処理のうち、確保できるのは1つだけ(条件付きの UPDATE)。確保できたら true。
  def self.claim(id, now: Time.current)
    where(id: id).where("claimed_at IS NULL OR claimed_at < ?", now - CLAIM_TTL).update_all(claimed_at: now, updated_at: now) == 1
  end

  def self.for_target(target)
    where(target_type: target.class.name, target_id: target.id)
  end

  def target_matches?(target)
    target.present? && target_type == target.class.name && target_id == target.id
  end

  def attached?
    ActiveStorage::Attachment.exists?(blob_id: blob_id)
  end

  def playable?
    verified?
  end

  def rejection_message
    rejection_reason.presence || "ファイルを確認できませんでした"
  end
end
