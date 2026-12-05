# NAKAMA のスレッドで、会員ごとに「どの投稿まで読んだか」(通知ベルの既読とは別)。
# last_read_chat_id より後の、自分以外の投稿が未読。画面に表示された範囲に応じて進め(business/thread_unread.js)、戻さない。
# 記録の無い会員(初めて開く・この機能より前からの参加者)には未読を出さない。過去の投稿を突然すべて未読にしないため。
class ProjectThreadRead < ApplicationRecord
  belongs_to :customer
  belongs_to :project_thread

  validates :last_read_chat_id, presence: true

  def self.last_read_chat_id_for(customer, thread)
    where(customer_id: customer.id, project_thread_id: thread.id).pick(:last_read_chat_id)
  end

  # 既読位置を chat_id まで進める。今の位置より前なら何もしない(戻さない)。
  # 同時に呼ばれても一意索引で1行にし、進める更新は条件付きの1文で行う(遅れて届いた古い位置で戻さない)。
  def self.advance!(customer:, thread:, chat_id:)
    attempts = 0
    begin
      record = find_or_create_by!(customer_id: customer.id, project_thread_id: thread.id) { |read| read.last_read_chat_id = chat_id }
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      retry if attempts < 2
      raise
    end
    where(id: record.id).where("last_read_chat_id < ?", chat_id).update_all(last_read_chat_id: chat_id, updated_at: Time.current)
    record.reload
  end
end
