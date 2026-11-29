# NAKAMA の個別メッセージの会話。2人の組につき1つ(小さい会員 ID を low、大きい方を high に入れて一意にする)。
# 送信できるか(会話が有効か)は保存せず、毎回 Business::DirectMessages::Policy で今の関係から判定する。
class BusinessDirectConversation < ApplicationRecord
  belongs_to :customer_low, class_name: "Customer"
  belongs_to :customer_high, class_name: "Customer"
  belongs_to :started_by, class_name: "Customer", optional: true

  has_many :messages, -> { order(:created_at, :id) }, class_name: "BusinessDirectMessage", dependent: :destroy

  validate :different_customers

  scope :for_customer, ->(customer) { where(customer_low_id: customer.id).or(where(customer_high_id: customer.id)) }

  def self.between(a, b)
    low, high = [a.id, b.id].minmax
    find_by(customer_low_id: low, customer_high_id: high)
  end

  # 無ければ作る。(low, high) の一意制約があるため、同時に始めても会話は1つだけになる。
  def self.find_or_start!(starter, other)
    low, high = [starter.id, other.id].minmax
    between(starter, other) || create!(customer_low_id: low, customer_high_id: high, started_by: starter)
  rescue ActiveRecord::RecordNotUnique
    find_by!(customer_low_id: low, customer_high_id: high)
  end

  def participant?(customer)
    customer.present? && [customer_low_id, customer_high_id].include?(customer.id)
  end

  def partner_for(customer)
    customer.id == customer_low_id ? customer_high : customer_low
  end

  def read_at_for(customer)
    customer.id == customer_low_id ? customer_low_read_at : customer_high_read_at
  end

  def mark_read!(customer, at: Time.current)
    column = customer.id == customer_low_id ? :customer_low_read_at : :customer_high_read_at
    update_column(column, at)
  end

  def unread_for?(customer)
    return false if last_message_at.blank?

    read_at = read_at_for(customer)
    read_at.nil? || last_message_at > read_at
  end

  private

  # 2人の組を1つの行にするため、小さい会員 ID を low に入れる((low, high) の一意制約と合わせて、組につき1件になる)。
  # MySQL は ON DELETE CASCADE 付きの外部キー列に CHECK 制約を付けられないため、並び順はここで検証する。
  def different_customers
    return if customer_low_id.blank? || customer_high_id.blank?

    errors.add(:base, "自分自身とは会話を始められません") if customer_low_id == customer_high_id
    errors.add(:base, "会話の参加者の並び順が不正です") if customer_low_id > customer_high_id
  end
end
