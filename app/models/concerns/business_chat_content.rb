# Business のコミュニティ タイムライン(CommunityPost) / プロジェクト チャット(ProjectChat) で共通の
# 「本文 + スタンプ + 添付ファイル」を扱う。
#
# 添付の閲覧は Business::ChatAttachmentsController 経由に限定し、ActiveStorage の
# 恒久的な blob URL(url_for / rails_blob_path)は画面に出さない。
module BusinessChatContent
  extend ActiveSupport::Concern

  include Stampable

  # Business のスタンプ選択タブ。素材・表示名は Stampable::STAMP_DEFINITIONS を再利用し、
  # music の3分類(シンプル / 人物 / どうぶつ)を「動物か、それ以外か」の2タブにまとめる。
  # 人物イラストは動物ではないため「シンプル」側に入れる(SVG → 人物 の順)。
  STAMP_TABS = {
    simple: { label: "シンプル", source_categories: %i[simple human] },
    animal: { label: "動物",     source_categories: %i[animal] }
  }.freeze

  # { tab => { label:, definitions: { key => definition } } }。
  # 選択 UI と許可リスト(STAMP_TYPES)はどちらもこの一覧から作り、両者がずれないようにする。
  # 素材のないレガシー絵文字スタンプ(Stampable::LEGACY_STAMP_LABELS)は含めない。
  STAMP_TAB_DEFINITIONS = STAMP_TABS.transform_values { |tab|
    by_category = Stampable.definitions_by_category
    definitions = tab[:source_categories].map { |category| by_category.fetch(category) }.reduce({}, :merge)
    { label: tab[:label], definitions: definitions.freeze }.freeze
  }.freeze

  STAMP_TYPES = STAMP_TAB_DEFINITIONS.values.flat_map { |tab| tab[:definitions].keys }.freeze

  MAX_ATTACHMENTS = 5
  MAX_ATTACHMENT_SIZE = 10.megabytes

  # 拡張子ごとに、中身(ActiveStorage が Marcel で判定した content_type)として許可する形式。
  # 拡張子と中身の両方が一致したものだけを受け付けるため、名前だけ偽装した実行ファイル等は弾かれる。
  # SVG / HTML は表示時にスクリプトが動く恐れがあるため許可しない。
  ALLOWED_ATTACHMENT_TYPES = {
    "jpg"  => %w[image/jpeg],
    "jpeg" => %w[image/jpeg],
    "png"  => %w[image/png],
    "gif"  => %w[image/gif],
    "webp" => %w[image/webp],
    "pdf"  => %w[application/pdf],
    # 旧 Office 形式は Marcel が OLE コンテナとしか判定できない場合がある。
    "doc"  => %w[application/msword application/x-ole-storage],
    "xls"  => %w[application/vnd.ms-excel application/x-ole-storage],
    "ppt"  => %w[application/vnd.ms-powerpoint application/x-ole-storage],
    "docx" => %w[application/vnd.openxmlformats-officedocument.wordprocessingml.document],
    "xlsx" => %w[application/vnd.openxmlformats-officedocument.spreadsheetml.sheet],
    "pptx" => %w[application/vnd.openxmlformats-officedocument.presentationml.presentation]
  }.freeze

  INLINE_IMAGE_TYPES = %w[image/jpeg image/png image/gif image/webp].freeze

  # 画面の案内・ファイル選択の accept 属性に使う。動画・音声(BusinessMediaUpload::FORMATS)も同じ添付ボタンから選ぶ。
  def self.accept_attribute
    [ALLOWED_ATTACHMENT_TYPES.keys.map { |ext| ".#{ext}" }.join(","), BusinessMediaUpload.accept_attribute].join(",")
  end

  def self.allowed_types_description
    "画像(JPG・PNG・GIF・WebP)、PDF、Word・Excel・PowerPoint、#{BusinessMediaUpload.allowed_types_description}"
  end

  # 動画・音声の添付(ブラウザから直接アップロードしたもの)か。
  def self.media?(attachment)
    BusinessMediaUpload.media_filename?(attachment.filename) && attachment.blob.respond_to?(:business_media_upload) &&
      attachment.blob.business_media_upload.present?
  end

  def self.limits_description
    "#{allowed_types_description}／画像・資料は1ファイル#{MAX_ATTACHMENT_SIZE / 1.megabyte}MBまで、#{BusinessMediaUpload.limits_description}" \
      "／合わせて最大#{MAX_ATTACHMENTS}件・合計#{BusinessMediaUpload::POST_TOTAL_MAX_SIZE / 1.megabyte}MBまで"
  end

  # タブ順(先頭が初期表示)を保ったタブ別のスタンプ定義。
  def self.stamp_tabs
    STAMP_TAB_DEFINITIONS
  end

  # 「シンプル」タブには同じ表示名の SVG と人物イラストが並ぶため、読み上げ・確認文では人物を区別する。
  def self.stamp_accessible_name(definition)
    definition[:category] == :human ? "#{definition[:label]}（人物）" : definition[:label]
  end

  def self.inline_image?(attachment)
    INLINE_IMAGE_TYPES.include?(attachment.content_type)
  end

  included do
    has_many_attached :attachments

    # legacy: この機能以前の投稿。投稿当時と同じ表示方式で描画する。
    # markdown: 書式ボタンがあった時期の投稿。Chat::MarkdownRenderer で描画する。
    # plain: 現在の入力欄(書式なし)の投稿。本文はすべて文字として表示し、改行と URL のリンクだけを付ける。
    # 過去の投稿は保存し直さず、それぞれの形式のまま表示する。
    enum content_format: { legacy: 0, markdown: 1, plain: 2 }, _prefix: :content_format

    # 送信済みのスタンプは変更されない限り再検証しない(許可リストを見直しても既存投稿は表示・保存できる)。
    validate :stamp_type_allowed_for_business, if: :will_save_change_to_stamp_type?
    validate :body_or_stamp_or_attachment_present
    validate :attachments_acceptable
    # 動画・音声は保存後に形式・長さを検証する(検証が済むまで誰にも再生させない)。
    after_create_commit :enqueue_business_media_verifications
  end

  private

  # Stampable 側の検証(全スタンプ)に加え、Business で用意したスタンプだけに絞る。
  def stamp_type_allowed_for_business
    return if stamp_type.blank? || STAMP_TYPES.include?(stamp_type)

    errors.add(:base, "選択されたスタンプは利用できません")
  end

  def body_or_stamp_or_attachment_present
    return if body.present? || stamped? || attachments.attached?

    errors.add(:base, "メッセージを入力するか、スタンプ・ファイルを選んでください")
  end

  def attachments_acceptable
    return unless attachments.attached?

    if attachments.size > MAX_ATTACHMENTS
      errors.add(:base, "添付ファイルは#{MAX_ATTACHMENTS}件までです")
    end

    if attachments.sum { |attachment| attachment.blob.byte_size.to_i } > BusinessMediaUpload::POST_TOTAL_MAX_SIZE
      errors.add(:base, "1回に添付できるファイルは合計#{BusinessMediaUpload::POST_TOTAL_MAX_SIZE / 1.megabyte}MBまでです")
    end

    # 動画・音声を含む投稿のときだけ記録を引く(画像・資料だけの投稿は従来どおり)。
    media_uploads =
      if attachments.any? { |attachment| BusinessMediaUpload.media_filename?(attachment.blob.filename) }
        BusinessMediaUpload.where(blob_id: attachments.map { |attachment| attachment.blob.id }.compact).index_by(&:blob_id)
      else
        {}
      end
    attachments.each do |attachment|
      blob = attachment.blob
      name = blob.filename.to_s
      extension = blob.filename.extension_without_delimiter.to_s.downcase

      if BusinessMediaUpload.media_filename?(name)
        # 確認は新しく付ける添付だけ(投稿済みの添付は、拒否された後も記録を残すため、後の保存で引っかけない)。
        media_attachment_acceptable(name, blob, media_uploads[blob.id]) if attachment.new_record?
        next
      end

      unless ALLOWED_ATTACHMENT_TYPES.fetch(extension, []).include?(blob.content_type)
        errors.add(:base, "「#{name}」は添付できない形式です")
        next
      end

      if blob.byte_size > MAX_ATTACHMENT_SIZE
        errors.add(:base, "「#{name}」は#{MAX_ATTACHMENT_SIZE / 1.megabyte}MBを超えています")
      end
    end
  end

  # 動画・音声は、ブラウザから保存先へ直接アップロードしたもの(BusinessMediaUpload の記録があるもの)だけを受け付ける
  # (フォームでそのまま送ると EC2 を通るため)。形式・長さの最終的な確認は保存後の検証で行う。
  # 投稿者本人がこの投稿の宛先に向けてアップロードしたものに限る(受付時に宛先への投稿権限を確かめている)。
  def media_attachment_acceptable(name, blob, upload)
    if upload.nil? || upload.rejected?
      errors.add(:base, "「#{name}」は添付できません。動画・音声は添付ボタンから選び直してください")
      return
    end
    unless upload.customer_id == customer_id && upload.target_matches?(business_media_target)
      errors.add(:base, "「#{name}」は添付できません。動画・音声は添付ボタンから選び直してください")
      return
    end
    format = BusinessMediaUpload.format_for(name)
    unless format[:kind].to_s == upload.kind && (format[:content_types] + [format[:canonical]]).include?(blob.content_type)
      errors.add(:base, "「#{name}」は添付できない形式です")
      return
    end
    max = BusinessMediaUpload.max_size_for(upload.kind)
    errors.add(:base, "「#{name}」は#{max / 1.megabyte}MBを超えています") if blob.byte_size > max
  end

  # 動画・音声のアップロードを受け付けた添付先と照らし合わせる、この投稿の宛先。
  def business_media_target
    case self
    when CommunityPost then community
    when ProjectChat then project_thread
    when BusinessDirectMessage then conversation
    end
  end

  def enqueue_business_media_verifications
    return unless attachments.any? { |attachment| BusinessMediaUpload.media_filename?(attachment.filename) }

    blob_ids = attachments.map { |attachment| attachment.blob_id }
    BusinessMediaUpload.pending.where(blob_id: blob_ids).pluck(:id).each do |upload_id|
      Business::MediaVerificationJob.perform_later(upload_id)
    end
  rescue StandardError => e
    # 登録できなくても投稿は保存済み。検証は片づけの処理(Business::MediaUploads::Cleanup)が積み直す。
    Rails.logger.error("[BusinessChatContent] media verification enqueue failed #{self.class.name}##{id} #{e.class}: #{e.message}")
  end
end
