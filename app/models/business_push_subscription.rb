# NAKAMA の Web Push の購読(端末・ブラウザごと)。ブラウザの PushSubscription の endpoint と暗号鍵を持つ。
# 1つの端末は1人の会員だけに紐づける(同じ端末で別のアカウントが購読し直したら付け替える)。
class BusinessPushSubscription < ApplicationRecord
  # 購読した端末を覚える署名付き cookie(endpoint の SHA-256)。ログアウト時にこの端末の購読だけを外すために使う。
  COOKIE_NAME = :nakama_push_endpoint
  # サーバーから送信先へ POST するため、送信先は主要なブラウザの Push サービスに限る(任意の URL へ送らない)。
  ALLOWED_HOST_PATTERNS = [
    /\A[a-z0-9-]+(\.[a-z0-9-]+)*\.push\.apple\.com\z/, # Safari(iPhone・iPad・Mac)
    /\Afcm\.googleapis\.com\z/,                         # Chrome・Edge(Android 含む)
    /\Aupdates\.push\.services\.mozilla\.com\z/,        # Firefox
    /\A[a-z0-9-]+\.notify\.windows\.com\z/              # Edge(Windows)
  ].freeze

  belongs_to :customer

  before_validation :assign_endpoint_digest
  validates :endpoint, :endpoint_digest, :p256dh, :auth, presence: true
  validates :p256dh, :auth, length: { maximum: 255 }
  validate :endpoint_must_be_known_push_service

  def self.digest(endpoint)
    Digest::SHA256.hexdigest(endpoint.to_s)
  end

  def self.allowed_endpoint?(endpoint)
    uri = URI.parse(endpoint.to_s)
    uri.is_a?(URI::HTTPS) && uri.host.present? && ALLOWED_HOST_PATTERNS.any? { |pattern| pattern.match?(uri.host.downcase) }
  rescue URI::InvalidURIError
    false
  end

  # 同じ端末(endpoint)の購読があれば、今の会員・鍵に付け替える。同時に登録されて一意制約に当たったら1回だけやり直す。
  def self.register!(customer:, endpoint:, p256dh:, auth:, user_agent: nil)
    attempts = 0
    begin
      record = find_or_initialize_by(endpoint_digest: digest(endpoint))
      record.assign_attributes(customer: customer, endpoint: endpoint, p256dh: p256dh, auth: auth, user_agent: user_agent.to_s.first(255).presence)
      record.save!
      record
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      retry if attempts == 1
      raise
    end
  end

  private

  def assign_endpoint_digest
    self.endpoint_digest = self.class.digest(endpoint) if endpoint.present?
  end

  def endpoint_must_be_known_push_service
    return if endpoint.blank? || self.class.allowed_endpoint?(endpoint)

    errors.add(:endpoint, "は対応していない送信先です")
  end
end
