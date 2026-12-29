# 各アプリの端末登録。送信先と署名 cookie はアプリ単位で分離する。
class PushSubscription < ApplicationRecord
  self.abstract_class = true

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
  def self.register!(customer:, endpoint:, p256dh:, auth:, user_agent: nil, **preferences)
    attempts = 0
    begin
      # 同時登録で競合した後は、同じトランザクション内でも最新の登録を読み直す。
      scope = attempts.zero? ? all : lock
      record = scope.find_or_initialize_by(endpoint_digest: digest(endpoint))
      record.assign_attributes(customer: customer, endpoint: endpoint, p256dh: p256dh, auth: auth, user_agent: user_agent.to_s.first(255).presence)
      record.assign_attributes(preferences)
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
