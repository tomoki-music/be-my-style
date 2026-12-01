# NAKAMA のプロジェクト内の案内。参加者に「このスレッドを見てほしい」と知らせ、タップでそのスレッドへ進ませる。
# 作れるのはスレッドを固定できる人(BusinessAccess#can_pin_project_thread?)。見えるのはプロジェクトの参加者だけ。
# 案内先のスレッドが削除されたら project_thread_id は NULL になり、案内は「削除されました」とだけ表示する
# (スレッド名や投稿の内容は残さない)。
class ProjectAnnouncement < ApplicationRecord
  MESSAGE_MAX_LENGTH = 100
  # プロジェクト詳細・スレッド一覧に出す件数(新しい順)。
  DISPLAY_LIMIT = 3

  belongs_to :project
  belongs_to :project_thread, optional: true
  # 作成者の会員データが完全削除されると NULL になる(案内は残す)。
  belongs_to :customer, optional: true
  # notifications に外部キーは無いため、案内の削除(プロジェクトの削除を含む)と一緒に消す。
  has_many :notifications, dependent: :delete_all

  validates :message, length: { maximum: MESSAGE_MAX_LENGTH }
  validates :project_thread, presence: true, on: :create
  validates :customer, presence: true, on: :create
  validate :project_thread_in_same_project, on: :create

  scope :recent, -> { order(created_at: :desc, id: :desc) }

  private

  def project_thread_in_same_project
    return if project_thread.nil? || project_thread.project_id == project_id

    errors.add(:project_thread, "はこのプロジェクトのスレッドを選んでください")
  end
end
