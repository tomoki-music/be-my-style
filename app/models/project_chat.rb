class ProjectChat < ApplicationRecord
  include BusinessChatContent

  belongs_to :project
  belongs_to :customer
  # 移行前の旧コードが書き込んだ行だけ NULL になり得る(rails business_project_threads:backfill で紐づける)。
  belongs_to :project_thread, optional: true
  # notifications に外部キーは無いため、投稿の削除(スレッド・プロジェクトの削除を含む)と一緒に消す。
  has_many :notifications, dependent: :delete_all
  has_many :reactions, class_name: "ProjectChatReaction", dependent: :delete_all
  has_many :mentions, class_name: "ProjectChatMention", dependent: :delete_all
  has_many :mentioned_customers, through: :mentions, source: :customer
  # 返信先(同じスレッドの投稿だけ)。返信先が削除されても返信は残り、reply_to_id はあるのに reply_to が無い状態になる
  # (画面では「元のメッセージは削除されました」。外部キーは無い)。
  belongs_to :reply_to, class_name: "ProjectChat", optional: true

  # スレッド指定の無い作成(旧導線)は「全体トーク」へ入れる。
  before_validation :assign_default_thread, on: :create
  validates :project_thread, presence: true, on: :create
  validate :project_thread_in_same_project
  validate :reply_to_in_same_thread, on: :create

  after_create_commit :touch_thread_last_posted_at

  REPLY_TO_MISSING_MESSAGE = "返信先のメッセージが見つかりませんでした（削除された可能性があります）。返信をやめて、もう一度送信してください。".freeze

  def reply?
    reply_to_id.present?
  end

  # 返信先の投稿が削除されている(記録は残っている)。
  def reply_to_deleted?
    reply? && reply_to.nil?
  end

  # 通知・メール・Push の文面を決めるための、この投稿と宛先の関係。同じ投稿から同じ人への通知は1件だけなので、
  # 当てはまるものが複数あれば次の順で1つに決める: 返信(相手の投稿への返信) > メンション(個別・@ALL) > 通常の投稿。
  # 返信先が削除された後は返信として扱わない(メンション・通常の文面になる)。
  def notification_kind_for(customer)
    return :reply if customer && reply_to && reply_to.customer_id == customer.id
    return :mention if customer && mentions.exists?(customer_id: customer.id)

    :post
  end

  # 本文のメンション記法 `[@表示名](customer:ID)` を「@表示名」にした文字列(メールなど、書式を付けない場所で使う)。
  # 表示名は、記録のある相手(ProjectChatMention)は現在の名前、それ以外は投稿時の名前。
  def body_text
    names = mentioned_customers.index_by(&:id)
    body.to_s.gsub(Business::ProjectChats::SyncMentions::ALL_REGEX, "@ALL").gsub(Chat::MarkdownRenderer::MENTION_REGEX) do
      customer = names[Regexp.last_match(2).to_i]
      "@#{customer ? (customer.is_deleted? ? ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL : customer.name) : Regexp.last_match(1)}"
    end
  end

  private

  def assign_default_thread
    self.project_thread ||= ProjectThread.default_for(project) if project
  end

  def project_thread_in_same_project
    return if project_thread.blank? || project_thread.project_id == project_id

    errors.add(:base, "スレッドが見つかりません")
  end

  # 返信先は同じスレッドの、いま存在する投稿だけ(別スレッド・別プロジェクト・削除済みの ID は受け付けない)。
  def reply_to_in_same_thread
    return if reply_to_id.blank?
    return if project_thread_id.present? && ProjectChat.where(id: reply_to_id, project_thread_id: project_thread_id).exists?

    errors.add(:base, REPLY_TO_MISSING_MESSAGE)
  end

  def touch_thread_last_posted_at
    project_thread&.update_column(:last_posted_at, created_at)
  end
end
