class Notification < ApplicationRecord
  LEARNING_ACTION_TYPES = {
    reminder: "learning_reminder",
    teacher_action: "learning_teacher_action",
    weekly_summary: "learning_weekly_summary"
  }.freeze

  default_scope -> { order(created_at: :desc) }
  belongs_to :event, optional: true
  belongs_to :comment, optional: true
  belongs_to :activity, optional: true
  belongs_to :community, optional: true
  belongs_to :post, optional: true
  belongs_to :project, optional: true
  belongs_to :chat_message, optional: true
  # Business スレッドへの投稿の通知(project_message)。旧データは NULL(プロジェクト単位の通知)。
  belongs_to :project_chat, optional: true
  # Business の案内(project_thread_announced)。Business::ProjectAnnouncements::Notify が立てる。
  belongs_to :project_announcement, optional: true

  # Business::ProjectThreads::NotifyPost が立てる。この通知の保存がコミットされた後にだけメールを登録する
  # (巻き戻った通知・一意制約で弾かれた重複ではメールを登録しない)。
  attr_accessor :deliver_project_chat_mail
  after_create_commit :enqueue_project_chat_mail, if: :deliver_project_chat_mail
  # Business::DirectMessages::Notify が立てる。個別メッセージの受信メールも、通知の保存がコミットされた後にだけ登録する。
  attr_accessor :deliver_direct_message_mail
  after_create_commit :enqueue_direct_message_mail, if: :deliver_direct_message_mail
  # Business::ProjectAnnouncements::Notify が立てる。案内のメールも、通知の保存がコミットされた後にだけ登録する。
  attr_accessor :deliver_project_announcement_mail
  after_create_commit :enqueue_project_announcement_mail, if: :deliver_project_announcement_mail
  # NAKAMA の通知は、購読している端末があれば Web Push でも知らせる(Business::WebPush::Deliver)。
  # 送るかどうかの最終判断(既読・NAKAMA の通知か・閲覧権限)は送信時に行う。ここでは対象外の通知でジョブを積まないよう絞るだけ。
  after_create_commit :enqueue_web_push, if: :web_push_candidate?
  # 再申請時は既読の行を未読に戻す。通常の既読化では送らない。
  after_commit :enqueue_music_web_push, on: [:create, :update], if: :new_music_alert?
  # follow は両方のベルに表示される。両アプリを購読した場合は操作元だけから送る。
  attr_accessor :follow_source

  belongs_to :visitor, class_name: 'Customer', foreign_key: 'visitor_id', optional: true
  belongs_to :visited, class_name: 'Customer', foreign_key: 'visited_id', optional: true

  # 退会済みの会員へは新しい通知を作らない。呼び出し側の多くは `notification.save if notification.valid?` のため、
  # ここで弾けば通知ごとに判定を書かなくても止まる。宛先は DB から読み直して判定する(画面を開いた後の退会にも対応)。
  validate :visited_customer_must_be_notifiable, on: :create

  BUSINESS_POST_ACTIONS = %w[like message].freeze
  BUSINESS_COMMUNITY_ACTIONS = %w[request accept].freeze
  # NAKAMA のスレッドの案内(Business::ProjectAnnouncements::Notify)。
  BUSINESS_PROJECT_ANNOUNCEMENT_ACTION = "project_thread_announced".freeze
  BUSINESS_PROJECT_ACTIONS = (%w[project_created project_joined project_message project_request project_accept] + [BUSINESS_PROJECT_ANNOUNCEMENT_ACTION]).freeze
  # NAKAMA の個別メッセージ(Business::DirectMessages::Notify)。
  BUSINESS_DIRECT_MESSAGE_ACTION = "business_direct_message".freeze

  # Business(NAKAMA)の通知一覧・ベルで扱う通知。music のチャット・イベント等は含めない。
  # request / accept は music のコミュニティでも使う action 名なので、Business コミュニティ分だけに絞る。
  # follow はフォロー関係がドメイン共通のため含める。
  def self.for_business
    business_only.or(where(action: "follow"))
  end

  # NAKAMA だけで使う通知(for_business から、ドメイン共通の follow を除いたもの)。
  def self.business_only
    business_community_ids = Community.where(domain_id: Domain.where(name: "business").select(:id)).select(:id)

    where(action: BUSINESS_POST_ACTIONS).where.not(post_id: nil)
      .or(where(action: BUSINESS_COMMUNITY_ACTIONS, community_id: business_community_ids))
      .or(where(action: BUSINESS_PROJECT_ACTIONS).where.not(project_id: nil))
      .or(where(action: BUSINESS_DIRECT_MESSAGE_ACTION))
  end

  # 音楽側(BeMyStyle)の通知ベル・通知一覧・ホーム画面アイコンで扱う通知。NAKAMA だけの通知は含めない(follow は両方に出る)。
  def self.for_music
    where.not(id: unscoped.business_only.select(:id))
  end

  scope :music_unread, -> { for_music.where(checked: false) }

  # Business の「画面内の通知」をオフにしていた間の通知(hidden_in_app)は、ベル・通知一覧に出さない。
  # オンに戻しても、オフの間の通知は出さない(オンに戻す前からある通知は従来どおり出る)。
  scope :shown_in_app, -> { where(hidden_in_app: false) }

  private

  def visited_customer_must_be_notifiable
    return if visited_id.blank? # visited_id 自体の必須チェックは DB の NOT NULL に任せる(既存どおり)
    return if Customer.notifiable_id?(visited_id)

    errors.add(:visited, "は退会済みのため通知できません")
  end

  # メールの登録に失敗しても、投稿と画面内の通知は保存済みのまま残す(投稿した人の画面をエラーにしない)。
  # 再実行しても通知は作り直さないため、このメールは送られない。調査できるよう通知 ID を記録する。
  def enqueue_direct_message_mail
    BusinessDirectMessageMailer.with(notification_id: id).new_message_mail.deliver_later
  rescue StandardError => e
    Rails.logger.error("[BusinessDirectMessageMailer] enqueue failed notification_id=#{id} #{e.class}: #{e.message}")
  end

  WEB_PUSH_ACTIONS = (BUSINESS_POST_ACTIONS + %w[follow] + BUSINESS_COMMUNITY_ACTIONS + BUSINESS_PROJECT_ACTIONS + [BUSINESS_DIRECT_MESSAGE_ACTION]).freeze

  def new_music_alert?
    return false if checked? || hidden_in_app? || visitor_id == visited_id
    return false unless saved_change_to_id? || saved_change_to_checked?(from: true, to: false)

    MusicWebPushDeliveryJob.supports?(action)
  end

  def enqueue_music_web_push
    return unless Business::WebPush::Config.enabled? && MusicPushSubscription.exists?(customer_id: visited_id)
    return if action == "follow" && follow_source != :music && BusinessPushSubscription.exists?(customer_id: visited_id)
    return unless Notification.for_music.exists?(id: id)

    MusicWebPushDeliveryJob.perform_later(id)
  rescue StandardError => e
    Rails.logger.error("[MusicWebPush] enqueue failed notification_id=#{id} #{e.class.name}")
  end

  def web_push_candidate?
    !hidden_in_app? && WEB_PUSH_ACTIONS.include?(action) && visited_id.present? &&
      Business::WebPush::Config.enabled? && BusinessPushSubscription.exists?(customer_id: visited_id)
  end

  # 登録に失敗しても、通知と元の操作(投稿など)はそのまま残す。
  def enqueue_web_push
    return if follow_source == :music && MusicPushSubscription.exists?(customer_id: visited_id)

    Business::WebPushDeliveryJob.perform_later(id)
  rescue StandardError => e
    Rails.logger.error("[Business::WebPush] enqueue failed notification_id=#{id} #{e.class}: #{e.message}")
  end

  def enqueue_project_announcement_mail
    BusinessProjectChatMailer.with(notification_id: id).thread_announcement_mail.deliver_later
  rescue StandardError => e
    Rails.logger.error("[BusinessProjectChatMailer] announcement enqueue failed notification_id=#{id} #{e.class}: #{e.message}")
  end

  def enqueue_project_chat_mail
    BusinessProjectChatMailer.with(notification_id: id).thread_post_mail.deliver_later
  rescue StandardError => e
    Rails.logger.error("[BusinessProjectChatMailer] enqueue failed notification_id=#{id} #{e.class}: #{e.message}")
  end
end
