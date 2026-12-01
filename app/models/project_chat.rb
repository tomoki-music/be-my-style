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

  # スレッド指定の無い作成(旧導線)は「全体トーク」へ入れる。
  before_validation :assign_default_thread, on: :create
  validates :project_thread, presence: true, on: :create
  validate :project_thread_in_same_project

  after_create_commit :touch_thread_last_posted_at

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

  def touch_thread_last_posted_at
    project_thread&.update_column(:last_posted_at, created_at)
  end
end
