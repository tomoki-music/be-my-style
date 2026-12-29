class Customer < ApplicationRecord
  include BusinessAccess

  MONTHLY_SESSION_CREDIT_AMOUNT = 1500
  FREE_MONTHLY_SINGING_DIAGNOSIS_LIMIT = 1
  SINGING_DIAGNOSIS_MONTHLY_LIMITS = {
    "free" => FREE_MONTHLY_SINGING_DIAGNOSIS_LIMIT,
    "light" => 5,
    "core" => 20,
    "premium" => nil
  }.freeze
  # イベントオーナー特典。プラン上限への加算ではなく、
  # 「プラン上限とこの回数の大きい方」を月間上限として適用する(実装は#singing_diagnosis_monthly_limit)。
  EVENT_OWNER_DIAGNOSIS_LIMIT = 5
  SIGN_UP_DOMAIN_NAMES = %w[music business learning singing].freeze
  # 退会したアカウントの表示名(ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL と同じ)。
  WITHDRAWN_NAME = "退会済みユーザー".freeze
  DEFAULT_SIGN_UP_DOMAIN = "music".freeze

  PLAN_OPTIONS = [
    ["free", "free"],
    ["light", "light"],
    ["core", "core"],
    ["premium", "premium"]
  ].freeze

  FEATURE_RULES = {
    music_direct_chat: %w[free light core premium],
    music_community_chat: %w[free light core premium],
    music_activity_create: %w[free light core premium],
    music_event_create: %w[core premium],
    music_community_mail: %w[premium],
    music_community_create: %w[premium],
    business_post_create: %w[free light core premium],
    business_community_post_create: %w[free light core premium],
    business_project_create: %w[core premium],
    business_community_create: %w[premium],
    singing_diagnosis_history: %w[free light core premium],
    singing_diagnosis_comparison: %w[light core premium],
    singing_diagnosis_advanced_feedback: %w[core premium],
    singing_next_practice_menu: %w[core premium],
    singing_monthly_growth_report: %w[core premium],
    singing_yearly_growth_report: %w[core premium],
    singing_monthly_ai_challenge: %w[core premium],
    singing_ai_challenge_progress: %w[core premium],
    singing_diagnosis_voice_type: %w[core premium],
    singing_diagnosis_priority: %w[premium],
    singing_diagnosis_ai_comment: %w[premium],
    singing_monthly_wrapped_share_image: %w[core premium],
    singing_yearly_wrapped_share_image: %w[premium],
    singing_achievement_badge_share_image: %w[core premium],
    singing_growth_circle_all_badges:       %w[premium]
  }.freeze

  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :trackable and :omniauthable
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable,
         :confirmable, :trackable

  extend ActiveHash::Associations::ActiveRecordExtensions
  belongs_to :prefecture

  has_one_attached :profile_image
  include ImagePositionable
  image_position_for :profile_image
  has_many :singing_share_images, dependent: :destroy
  has_many :singing_generated_recap_movies, dependent: :destroy
  has_many :customer_domains, dependent: :destroy
  has_many :domains, through: :customer_domains
  has_one :subscription
  has_many :admin_notifications, dependent: :destroy

  attr_accessor :domain_name

  has_many :customer_parts, dependent: :destroy
  has_many :parts, through: :customer_parts, dependent: :destroy
  has_many :customer_genres, dependent: :destroy
  has_many :genres, through: :customer_genres, dependent: :destroy
  has_many :relationships, class_name: "Relationship", foreign_key: "follower_id", dependent: :destroy
  has_many :reverse_of_relationships, class_name: "Relationship", foreign_key: "followed_id", dependent: :destroy
  has_many :followings, through: :relationships, source: :followed, dependent: :destroy
  has_many :followers, through: :reverse_of_relationships, source: :follower, dependent: :destroy
  has_many :active_notifications, class_name: 'Notification', foreign_key: 'visitor_id', dependent: :destroy
  has_many :passive_notifications, class_name: 'Notification', foreign_key: 'visited_id', dependent: :destroy
  has_one :business_notification_setting, dependent: :destroy
  has_many :business_push_subscriptions, dependent: :delete_all
  has_many :music_push_subscriptions, dependent: :delete_all
  has_many :project_thread_reads, dependent: :delete_all
  has_one :business_signup_invitation, dependent: :delete
  has_many :chat_room_customers, dependent: :destroy
  has_many :chat_rooms, through: :chat_room_customers, dependent: :destroy
  has_many :communities, through: :chat_room_customers, dependent: :destroy
  has_many :chat_messages, dependent: :destroy
  has_many :received_chat_mentions, class_name: "ChatMention", foreign_key: "mentioned_customer_id", dependent: :destroy
  has_many :mentioning_chat_messages, through: :received_chat_mentions, source: :chat_message
  has_many :community_customers, dependent: :destroy
  has_many :communities, through: :community_customers, dependent: :destroy
  has_many :permits, dependent: :destroy
  has_many :activities, dependent: :destroy
  has_many :favorites, dependent: :destroy
  has_many :comments, dependent: :destroy
  has_many :events, dependent: :destroy
  has_many :song_templates, dependent: :nullify
  has_many :song_customers, dependent: :destroy
  has_many :songs, through: :song_customers, dependent: :destroy
  has_many :join_part_customers, dependent: :destroy
  has_many :join_parts, through: :join_part_customers, dependent: :destroy
  has_many :song_cheers, dependent: :destroy
  has_many :event_band_cheers, dependent: :destroy
  has_many :event_band_members, dependent: :nullify
  has_many :requests, dependent: :destroy
  has_many :customer_song_parts, dependent: :destroy
  has_many :customer_feedbacks, dependent: :destroy

  has_many :community_owners, dependent: :destroy
  has_many :owned_communities, through: :community_owners, source: :community
  accepts_nested_attributes_for :community_owners, allow_destroy: true

  has_many :community_event_editors, dependent: :destroy
  has_many :edited_communities, through: :community_event_editors, source: :community

  has_one :member_profile, dependent: :destroy
  accepts_nested_attributes_for :member_profile

  validates :name, presence: true, length: {maximum: 20}
  validates :email, uniqueness: true, presence: true
  validates :domain_name, presence: true, inclusion: { in: SIGN_UP_DOMAIN_NAMES }, on: :create
  # validates :customer_parts, presence: true

  # 加入年月日（コミュニティに加入した日）。基本は BeMyStyle 登録日だが、
  # 以前からコミュニティに参加している場合などはプロフィール編集で変更できる。
  before_validation :set_default_joined_on, on: :create
  validates :joined_on, presence: true
  validate :joined_on_cannot_be_in_the_future

  # 最終アクティビティ日時。ログイン継続中の利用を記録する last_active_at と、
  # Devise trackable の current_sign_in_at のうち「未来ではない最新の日時」を返す。
  # 片方が異常データ（未来日時）でも、もう片方が正常ならそちらを返す。
  # 両方 nil、または両方が未来なら nil。
  # どちらも customers レコードの属性のみで完結し、関連を辿らないため N+1 を発生させない。
  # now: 境界判定の基準時刻。呼び出し側が別の用途でも同じ now を使いたい場合に渡す。
  def latest_activity_at(now: Time.current)
    [last_active_at, current_sign_in_at].compact.reject { |time| time > now }.max
  end

  # 最近アクティブか（アクティブ状態のアイコン表示などに使う共通判定）。
  # ちょうど1か月前は true（境界を含む）。正確な最終利用日時は画面へ公開しない。
  def recently_active?
    return false if is_deleted?

    now = Time.current
    activity_at = latest_activity_at(now: now)
    activity_at.present? && activity_at >= now - 1.month
  end

  # アバターのアクティブ状態インジケーター（緑/黄/灰の丸）用の 3 段階分類。
  # 判定は latest_activity_at（= last_active_at と Devise trackable の
  # current_sign_in_at のうち未来でない最新の日時）で行う。ログイン直後だけでなく、
  # ログイン中の通常操作（ApplicationController の track_customer_activity 経由で
  # last_active_at を更新）も「アクティブ」に反映されるようにするため。
  # 正確な日時や「○日前」は画面へ公開しない。
  #   24 時間以内 → :active   （アクティブ・緑）
  #   1 週間以内  → :semi     （ややアクティブ・黄）
  #   1 か月以内  → :dormant  （しばらく前・灰）
  #   それ以前 / 利用履歴なし / 退会 → nil（丸を表示しない）
  # 各境界はその時刻ちょうどを含む（>=）。dormant の 1.month は固定 30 日ではなく
  # ActiveSupport の暦上の 1 か月（now から 1.month 引いた時刻）で判定する。
  LOGIN_ACTIVITY_WINDOWS = {
    active: 1.day,
    semi: 1.week,
    dormant: 1.month
  }.freeze

  def login_activity_level
    return nil if is_deleted?

    now = Time.current
    activity_at = latest_activity_at(now: now)
    return nil if activity_at.blank?

    LOGIN_ACTIVITY_WINDOWS.each do |level, window|
      return level if activity_at >= now - window
    end
    nil
  end

  # business
  has_many :posts, dependent: :destroy
  has_many :likes, dependent: :destroy
  has_many :messages, dependent: :destroy

  has_many :community_posts

  # 作成者を完全削除しても、ほかの参加者のスレッド・投稿を含むプロジェクトは残す(作成者欄は「退会済み」表示)。
  has_many :projects, dependent: :nullify
  has_many :project_members, dependent: :destroy
  has_many :joined_projects, through: :project_members, source: :project
  has_many :project_join_requests, dependent: :destroy
  # 作成者を完全削除しても、スレッドとほかの参加者の会話は残す(作成者欄は「退会済み」表示)。
  has_many :project_threads, dependent: :nullify
  has_many :community_access_suspensions, dependent: :destroy
  has_many :project_access_suspensions, dependent: :destroy
  has_many :issued_community_access_suspensions, class_name: "CommunityAccessSuspension", foreign_key: :suspended_by_id, dependent: :nullify
  has_many :issued_project_access_suspensions, class_name: "ProjectAccessSuspension", foreign_key: :suspended_by_id, dependent: :nullify
  has_many :issued_project_invitation_links, class_name: "ProjectInvitationLink", foreign_key: :created_by_id, dependent: :nullify
  has_many :learning_students, dependent: :destroy
  has_many :learning_school_groups, dependent: :destroy
  has_many :learning_training_masters, dependent: :destroy
  has_many :learning_student_trainings, dependent: :destroy
  has_many :learning_progress_logs, dependent: :destroy
  has_many :learning_assignments, dependent: :destroy
  has_many :learning_bands, dependent: :destroy
  has_many :learning_band_memberships, through: :learning_bands
  has_many :learning_band_trainings, dependent: :destroy
  has_one :learning_notification_setting,
          class_name: "Learning::NotificationSetting",
          dependent: :destroy
  has_many :learning_notification_logs,
           class_name: "Learning::NotificationLog",
           dependent: :destroy
  has_many :learning_line_connections,
           class_name: "Learning::LineConnection",
           dependent: :destroy
  has_many :learning_line_message_templates,
           dependent: :destroy
  has_many :singing_diagnoses, dependent: :destroy
  has_many :singing_ai_challenge_progresses, dependent: :destroy
  has_many :singing_badges, dependent: :destroy
  has_many :singing_achievement_badges, dependent: :destroy
  has_many :singing_daily_challenge_progresses, dependent: :destroy
  has_many :singing_battles_as_challenger, class_name: "SingingBattle", foreign_key: :challenger_id, dependent: :destroy
  has_many :singing_battles_as_opponent, class_name: "SingingBattle", foreign_key: :opponent_id, dependent: :nullify
  has_many :singing_profile_reactions, dependent: :destroy
  has_many :received_singing_profile_reactions,
           class_name: "SingingProfileReaction",
           foreign_key: "target_customer_id",
           dependent: :destroy
  has_many :singing_cheer_reactions, dependent: :destroy
  has_many :received_singing_cheer_reactions,
           class_name: "SingingCheerReaction",
           foreign_key: "target_customer_id",
           dependent: :destroy

  # ストライプ（権限制御）
  def active_subscription
    subscription&.status == "active" ? subscription : nil
  end

  def plan
    active_subscription&.plan || "free"
  end

  def subscribed?
    active_subscription.present?
  end

  def paid_plan?
    plan != "free"
  end

  def subscription_plan
    plan
  end

  def subscription_status
    active_subscription&.status || subscription&.status || "free"
  end

  def stripe_managed_subscription?
    subscription&.stripe_customer_id.present? && subscription&.stripe_subscription_id.present?
  end

  def stale_subscription?
    subscribed? && !stripe_managed_subscription?
  end

  def clear_stale_subscription!
    return unless stale_subscription?

    subscription.update!(
      status: "canceled",
      plan: nil,
      stripe_customer_id: nil,
      stripe_subscription_id: nil
    )
  end

  def plan_badge_label
    plan.to_s.upcase
  end

  def session_credit_amount
    MONTHLY_SESSION_CREDIT_AMOUNT
  end

  def session_credit_available_for?(event:)
    return false unless paid_plan?

    monthly_credited_participation_scope(event).none?
  end

  def session_credit_amount_for(event)
    return 0 unless session_credit_available_for?(event: event)

    [event.entrance_fee.to_i, session_credit_amount].min
  end

  def light?
    plan == "light"
  end

  def core?
    %w[core premium].include?(plan)
  end

  def premium?
    plan == "premium"
  end

  def singing_diagnosis_monthly_limited?
    singing_diagnosis_monthly_limit.present?
  end

  def singing_diagnosis_monthly_limit
    return nil if admin?

    base_limit = plan_singing_diagnosis_monthly_limit
    return base_limit unless event_owner_diagnosis_bonus_active?

    [base_limit, EVENT_OWNER_DIAGNOSIS_LIMIT].max
  end

  # コミュニティオーナー・イベント編集者(マネージャー)としての恒常的な資格。
  # 特定の月にイベントを開催しているかは問わない(役割を保持している限り継続する特典のため)。
  # 1回のリクエスト内で複数回参照されるため、EXISTSクエリの重複実行を避けるためメモ化する。
  def event_owner_eligible?
    return @event_owner_eligible if defined?(@event_owner_eligible)

    @event_owner_eligible = manageable_communities.exists? || edited_communities.exists?
  end

  # イベントオーナー特典が実際に月間上限を引き上げているかどうか。
  # LIGHT以上のようにプラン上限が既にEVENT_OWNER_DIAGNOSIS_LIMIT以上の場合は
  # 特典があっても上限は変わらないため、UI側の「特典適用中」表示はこちらを使う。
  def event_owner_diagnosis_bonus_active?
    return false if admin?
    return false unless event_owner_eligible?

    limit = plan_singing_diagnosis_monthly_limit
    limit.present? && limit < EVENT_OWNER_DIAGNOSIS_LIMIT
  end

  def monthly_singing_diagnosis_count(reference_time = Time.current)
    singing_diagnoses.completed.where(created_at: reference_time.in_time_zone.all_month).count
  end

  def remaining_singing_diagnosis_quota(reference_time = Time.current)
    limit = singing_diagnosis_monthly_limit
    return nil if limit.nil?

    [limit - monthly_singing_diagnosis_count(reference_time), 0].max
  end

  def can_create_singing_diagnosis?(reference_time = Time.current)
    limit = singing_diagnosis_monthly_limit
    return true if limit.nil?

    monthly_singing_diagnosis_count(reference_time) < limit
  end

  def singer_rank
    Singing::SingerRankService.rank_for(singing_xp)
  end

  def singer_rank_progress
    Singing::SingerRankService.xp_progress(singing_xp)
  end

  def singer_next_rank
    Singing::SingerRankService.next_rank_for(singing_xp)
  end

  # community を渡すと、その Business コミュニティのお試し設定(有料プラン制限の解除)も考慮する。
  # ここはプラン判定のみ。参加・管理などの権限チェックは呼び出し側で別途行う。
  def has_feature?(feature_key, community: nil)
    return true if admin?
    return true if community&.plan_restrictions_waived_for?(feature_key)

    allowed_plans = FEATURE_RULES[feature_key.to_sym]
    return false if allowed_plans.blank?

    allowed_plans.include?(plan)
  end

  def self.subscription_plan_options
    PLAN_OPTIONS
  end

  def sync_subscription_plan!(next_plan)
    normalized_plan = next_plan.presence || "free"

    if normalized_plan == "free"
      subscription&.update!(status: "canceled", plan: nil)
      return
    end

    record = subscription || build_subscription
    record.plan = normalized_plan
    record.status = "active"
    record.save!
  end

  private

  def monthly_credited_participation_scope(event)
    month_range = event.event_start_time.in_time_zone.all_month

    join_part_customers
      .with_session_credit
      .joins(join_part: { song: :event })
      .where(events: { event_start_time: month_range })
  end

  # 明示的に joined_on が渡された場合は上書きしない。未設定の場合のみ登録日を入れる。
  def set_default_joined_on
    self.joined_on ||= Date.current
  end

  def joined_on_cannot_be_in_the_future
    return if joined_on.blank?
    return unless joined_on > Date.current

    errors.add(:joined_on, :in_the_future)
  end

  def plan_singing_diagnosis_monthly_limit
    SINGING_DIAGNOSIS_MONTHLY_LIMITS.fetch(plan, FREE_MONTHLY_SINGING_DIAGNOSIS_LIMIT)
  end

  public

  # ドメイン管理
  def has_domain?(name)
    domains.exists?(name: name)
  end
  
  def music_user?
    domains.exists?(name: "music")
  end

  def business_user?
    domains.exists?(name: "business")
  end

  def learning_user?
    domains.exists?(name: "learning")
  end

  def singing_user?
    domains.exists?(name: "singing")
  end

  def normalized_domain_name
    domain_name.to_s.strip.downcase.presence
  end

  # 汎用型（ビジネス・音楽etc）
  def can_manage_community?(community)
    return true if admin?
    return false if community.blank?
    return true if community.owner_id == id
    return true if community_owner_of?(community)
    false
  end

  def community_owner_of?(community)
    owned_communities.exists?(id: community.id)
  end

  # 削除は取り消せないため、管理権限(CommunityOwner)の付与だけでは許可せずオーナー本人と管理者に限る。
  def can_destroy_community?(community)
    return false if community.blank?

    admin? || community.owner_id == id
  end

  # 公開画面の自己申告制イベント編集者(一般メンバーへの個別付与)は廃止したため、
  # CommunityEventEditorレコードは「管理画面がis_owner: managerへ設定した正式な
  # マネージャー役職」の担当コミュニティ判定にのみ使用する。manager?でない場合は
  # レコードが残っていても権限を持たない。
  def event_editor_of?(community)
    return false if community.blank?
    return false unless manager?

    edited_communities.exists?(id: community.id)
  end

  def manageable_communities
    owned_ids = owned_communities.select(:id)
    Community.where(owner_id: id).or(Community.where(id: owned_ids)).distinct
  end

  # 自己申告の演奏可能曲(CustomerSongPart)登録画面で選択できるSongの範囲。
  # 「曲が所属するイベント・コミュニティとの関係」をサーバー側で検証するため、
  # 自分が所属するコミュニティのイベントに紐づくSongのみに絞る。
  def eligible_songs_for_song_part
    Song.where(event_id: Event.hosted_by(communities.select(:id)).select(:id))
  end

  # 退会機能
  # 一般・公開画面で「現役ユーザーのみ」を対象にする際に使う共通scope。
  # default_scopeにはしない(管理画面での退会ユーザー確認・購入者に紐づく
  # 過去データ参照など、is_deletedを問わず全件扱いたい箇所が別途存在するため)。
  scope :active, -> { where(is_deleted: false) }

  # 通知(メール・LINE・画面内の通知)を新しく作る・届けてよい会員。退会(本人の退会・管理画面の退会)は除く。
  # 宛先を選ぶときだけでなく、配信の直前にも Customer.notifiable_id? で DB から確かめ直す。
  # withdrawn_at 列が無い間(デプロイでコードを置き換えてから db:migrate が終わるまで)も、cron などの
  # 別プロセスが新しいコードで通知を送れるよう、列が無ければ従来どおり is_deleted だけで判定する。
  scope :notifiable, lambda {
    withdrawn_at_column? ? where(is_deleted: false, withdrawn_at: nil) : where(is_deleted: false)
  }

  def self.withdrawn_at_column?
    column_names.include?("withdrawn_at")
  end

  def self.notifiable_id?(customer_id)
    customer_id.present? && notifiable.exists?(id: customer_id)
  end

  def notifiable?
    !is_deleted? && !withdrawn?
  end

  # 退会を確定したアカウント(Customers::Withdrawal::Execute。本人の退会と管理画面の「退会」の両方)。
  # 2026-11 より前に管理画面で「退会」にした会員は is_deleted のみで、withdrawn_at は空(個人情報は残っている)。
  def withdrawn?
    has_attribute?(:withdrawn_at) && withdrawn_at.present?
  end

  # 本人が退会したアカウントは、管理画面からも「有効」に戻させない(プロフィールは削除済みで、元の状態に戻せないため)。
  validate :withdrawn_account_cannot_be_restored

  def active_for_authentication?
    return false if withdrawn?
    return true if is_owner == 1
    super && !is_deleted
  end

  def inactive_message
    !is_deleted && !withdrawn? ? super : :deleted_account
  end

  # 退会済みのアカウントへは、パスワード再設定・メール確認などの Devise のメールも送らない。
  # (退会時にメールアドレスは届かない宛先へ置き換えるが、それだけに頼らない)
  # NAKAMA の画面から送るときは、その案内として送る(Public::Mailer)。
  def send_devise_notification(notification, *args)
    return unless notifiable?

    brand = Current.devise_mail_brand
    return super unless brand && Public::Mailer::BRANDED_NOTIFICATIONS.include?(notification)

    opts = args.extract_options!
    super(notification, *args, opts.merge(Public::Mailer::BRAND_OPTION => brand))
  end

  enum sex: {
    gender_private: 0,
    male: 1,
    female: 2,
    others: 3,
  }, _prefix: true

  enum activity_stance: {
    beginner: 0,
    mypace: 1,
    tightly: 2,
  }, _prefix: true

  enum is_owner: { general: 0, admin: 1, community_owner: 2, manager: 3 }

  enum singing_coach_personality: {
    passionate: 0,
    gentle:     1,
    artist:     2
  }, _prefix: :coach

  def self.is_owners_i18n
    is_owners.keys.index_with { |k| I18n.t("activerecord.attributes.customer.is_owner.#{k}") }
  end
  
  def available_communities_for_event
    return Community.all if admin?

    manageable_communities
  end

  def eligible_to_create_event_for?(community = nil)
    return true if admin?
    return false unless can_create_events_by_plan?
    return can_manage_community?(community) if community.present?

    manageable_communities.exists?
  end

  # 管理コミュニティ権限（admin付与のCommunityOwner）があるコミュニティは、
  # Coreプラン以上の判定を問わずイベント作成を許可する。
  def can_create_event?(community = nil)
    return true if admin?
    return true if community.present? && can_manage_community?(community)
    return true if community.blank? && manageable_communities.exists?
    return false unless can_create_events_by_plan?
    return true if community.blank?

    eligible_to_create_event_for?(community) && event_creation_required_plan_met?(community)
  end

  def can_create_events_by_plan?
    has_feature?(:music_event_create)
  end

  def event_creation_required_plan_met?(community)
    return false if community.blank?

    case community.required_plan_for_event_creation
    when "premium"
      premium?
    when "core"
      %w[core premium].include?(plan)
    else
      false
    end
  end

  def can_create_project_for?(community)
    return true if admin?
    return true if can_manage_community?(community)
    return false unless has_feature?(:business_project_create, community: community)

    community.present? && communities.exists?(id: community.id)
  end

  # サイト管理者だけ。イベント作成者・コミュニティ運営者・イベント編集者には許可しない。
  def can_manage_event_hosting_communities?
    admin?
  end

  def can_edit_event?(event)
    return true if admin?
    return true if event.customer_id == id
    return false unless event.community
    return true if can_manage_community?(event.community)

    event_editor_of?(event.community)
  end

  def can_destroy_event?(event)
    return true if admin?
    return true if event.customer_id == id
    return false unless event.community

    can_manage_community?(event.community)
  end

  # 演奏経験者へのエントリー依頼(楽曲表の依頼UI・確認画面・送信)を行えるか。
  # 削除権限(can_destroy_event?)の対象に、主催コミュニティを担当する正式なマネージャーを加える。
  # 担当範囲は can_edit_event? と同じく主催(event.community)だけで判定し、共催先の担当者には与えない。
  # 削除や主催者の付け替えの権限は広げないため、can_destroy_event? 自体は変更しない。
  def can_request_entry_invitation?(event)
    return false if event.blank?
    return true if can_destroy_event?(event)

    event_editor_of?(event.community)
  end

  # 集金チェック票の閲覧・更新。システム管理者と、主催コミュニティ(event.community)のオーナー
  # (owner_id / CommunityOwner)だけに許可する。イベント作成者やマネージャー(CommunityEventEditor)は、
  # その立場だけでは許可しない。共催先のオーナーにも与えない。
  def can_manage_event_payment_checks?(event)
    return false if event.blank?
    return true if admin?
    return false if event.community.blank?

    can_manage_community?(event.community)
  end

  def withdrawn_account_cannot_be_restored
    return unless withdrawn? && !is_deleted?

    errors.add(:is_deleted, "は退会の手続きが済んだアカウントのため、有効に戻せません")
  end
  private :withdrawn_account_cannot_be_restored

  def update_without_password(params, *options)
    params.delete(:password)
    params.delete(:password_confirmation)
    
    assign_attributes(params)
    save(validate: true)
  end
  

  def update_password(params, *options)
    if params[:password].blank?
      params.delete(:password)
      params.delete(:password_confirmation) if params[:password_confirmation].blank?
    end
 
    result = update(params, *options)
    clean_up_passwords
    result
  end

  def follow(customer_id)
    return if id == customer_id
    relationships.create(followed_id: customer_id)
  end
  def unfollow(customer_id)
    relationships.find_by(followed_id: customer_id).destroy
  end
  def following?(customer)
    followings.include?(customer)
  end

  def create_notification_follow(current_customer)
    temp = Notification.where(["visitor_id = ? and visited_id = ? and action = ? ",current_customer.id, id, 'follow'])
    if temp.blank?
      notification = current_customer.active_notifications.new(
        visited_id: id,
        action: 'follow',
        follow_source: :music
      )
      notification.save if notification.valid?
    end
  end

  def business_notification_follow(current_customer)
    return if current_customer.id == id

    temp = Notification.where(["visitor_id = ? and visited_id = ? and action = ? ",current_customer.id, id, 'follow'])
    if temp.blank?
      notification = current_customer.active_notifications.new(
        visited_id: id,
        action: 'follow',
        follow_source: :business,
        hidden_in_app: !business_in_app_notifications_enabled?
      )
      notification.save if notification.valid?
    end
  end

  def create_notification_favorite(current_customer, activity_id)
    temp = Notification.where(["visitor_id = ? and visited_id = ? and action = ? and activity_id = ?",current_customer.id, id, 'favorite', activity_id])
    if temp.blank?
      notification = current_customer.active_notifications.new(
        visited_id: id,
        action: 'favorite',
        activity_id: activity_id,
      )
      notification.save if notification.valid?
    end
  end

  def create_notification_activity_reaction(current_customer, activity_id, reaction_type)
    return if current_customer.blank? || current_customer.id == id

    action = ActivityReaction.notification_action_for(reaction_type)
    return if action.blank?

    temp = Notification.where(
      visitor_id: current_customer.id,
      visited_id: id,
      action: action,
      activity_id: activity_id
    )
    if temp.blank?
      notification = current_customer.active_notifications.new(
        visited_id: id,
        action: action,
        activity_id: activity_id,
      )
      notification.save if notification.valid?
    end
  end

  def create_notification_singing_profile_reaction(current_customer, reaction_type)
    return if current_customer.blank? || current_customer.id == id

    action = SingingProfileReaction.notification_action_for(reaction_type)
    return if action.blank?

    temp = Notification.where(
      visitor_id: current_customer.id,
      visited_id: id,
      action: action
    )
    if temp.blank?
      notification = current_customer.active_notifications.new(
        visited_id: id,
        action: action
      )
      notification.save if notification.valid?
    end
  end

  def create_notification_singing_cheer_reaction(current_customer, reaction_type)
    return if current_customer.blank? || current_customer.id == id

    action = SingingCheerReaction.notification_action_for(reaction_type)
    return if action.blank?

    temp = Notification.where(
      visitor_id: current_customer.id,
      visited_id: id,
      action: action
    )
    if temp.blank?
      notification = current_customer.active_notifications.new(
        visited_id: id,
        action: action
      )
      notification.save if notification.valid?
    end
  end

  def create_notification_comment(current_customer, activity_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'comment',
      activity_id: activity_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_request_msg(current_customer, event_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'request-msg',
      event_id: event_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_chat(current_customer)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'chat',
    )
    notification.save if notification.valid?
  end

  def create_notification_group_chat(current_customer, community_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'group_chat',
      community_id: community_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_mention_dm(current_customer, chat_message)
    return if current_customer.blank? || current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'mention_dm',
      chat_message_id: chat_message.id,
    )
    notification.save if notification.valid?
  end

  def create_notification_mention_community(current_customer, chat_message)
    return if current_customer.blank? || current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'mention_community',
      community_id: chat_message.community_id,
      chat_message_id: chat_message.id,
    )
    notification.save if notification.valid?
  end

  def create_notification_mention_request(current_customer, event_id)
    return if current_customer.blank? || current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'mention_request',
      event_id: event_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_reply_dm(current_customer, chat_message)
    return false if current_customer.blank? || current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'reply_dm',
      chat_message_id: chat_message.id,
    )
    notification.save if notification.valid?
  end

  def create_notification_reply_community(current_customer, chat_message)
    return false if current_customer.blank? || current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'reply_community',
      community_id: chat_message.community_id,
      chat_message_id: chat_message.id,
    )
    notification.save if notification.valid?
  end

  def create_notification_request(current_customer, community_id)
    JoinRequestNotifications.notify!(
      applicant: current_customer,
      recipient: self,
      action: JoinRequestNotifications::COMMUNITY_ACTION,
      community_id: community_id
    )
  end

  def create_notification_request_cancel(current_customer, community_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'request_cancel',
      community_id: community_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_accept(current_customer, community_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'accept',
      community_id: community_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_leave(current_customer, community_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'leave',
      community_id: community_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_activity_for_community(current_customer, activity_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'activity_for_community',
      activity_id: activity_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_activity_for_follow(current_customer, activity_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'activity_for_follow',
      activity_id: activity_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_event_for_community(current_customer, event_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'event_for_community',
      event_id: event_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_event_for_follow(current_customer, event_id)
    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'event_for_follow',
      event_id: event_id,
    )
    notification.save if notification.valid?
  end

  def create_notification_join_event(current_customer, event_id)
    temp = Notification.where(["visitor_id = ? and visited_id = ? and action = ? and event_id = ?",current_customer.id, id, 'join_event', event_id])
    if temp.blank?
      notification = current_customer.active_notifications.new(
        visited_id: id,
        action: 'join_event',
        event_id: event_id,
      )
      notification.save if notification.valid?
    end
  end

  # ビジネス（NAKAMA）の通知設定。設定を保存していない会員は、従来どおり共通のメール受信設定(confirm_mail)と
  # 画面内の通知オンで扱う(既存会員の受信挙動を変えない)。保存後は Business 側の設定だけに従い、音楽側の
  # confirm_mail の変更は影響しない(逆に Business 側の保存も confirm_mail を変えない)。
  # confirm_mail の既定値はオンなので、新規登録した人はメール・画面内ともオンで始まる。設定を保存していなくても
  # confirm_mail をオフにしている人は、Business の専用設定ができる前から NAKAMA のメールも止めていたため、オフのまま扱う。
  # 端末への通知(Web Push)はこの設定とは別で、本人が通知設定の画面でブラウザ・OS の許可を得て登録した端末にだけ送る。
  def business_notification_setting_or_default
    business_notification_setting ||
      BusinessNotificationSetting.new(customer: self, email_enabled: confirm_mail == true, in_app_enabled: true)
  end

  def business_email_notifications_enabled?
    business_notification_setting_or_default.email_enabled?
  end

  def business_in_app_notifications_enabled?
    business_notification_setting_or_default.in_app_enabled?
  end

  # ビジネス（NAKAMA）
  def business_notification_request(current_customer, community_id)
    JoinRequestNotifications.notify!(
      applicant: current_customer,
      recipient: self,
      action: JoinRequestNotifications::COMMUNITY_ACTION,
      community_id: community_id,
      hidden_in_app: !business_in_app_notifications_enabled?
    )
  end

  def business_notification_accept(current_customer, community_id)
    return if current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'accept',
      community_id: community_id,
      hidden_in_app: !business_in_app_notifications_enabled?
    )
    notification.save if notification.valid?
  end

  def business_notification_project_created(current_customer, project)
    return if current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'project_created',
      community_id: project.community_id,
      project_id: project.id,
      hidden_in_app: !business_in_app_notifications_enabled?
    )
    notification.save if notification.valid?
  end

  def business_notification_project_joined(current_customer, project)
    return if current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'project_joined',
      community_id: project.community_id,
      project_id: project.id,
      hidden_in_app: !business_in_app_notifications_enabled?
    )
    notification.save if notification.valid?
  end

  def business_notification_project_request(current_customer, project)
    JoinRequestNotifications.notify!(
      applicant: current_customer,
      recipient: self,
      action: JoinRequestNotifications::PROJECT_ACTION,
      community_id: project.community_id,
      project_id: project.id,
      hidden_in_app: !business_in_app_notifications_enabled?
    )
  end

  def business_notification_project_accept(current_customer, project)
    return if current_customer.id == id

    notification = current_customer.active_notifications.new(
      visited_id: id,
      action: 'project_accept',
      community_id: project.community_id,
      project_id: project.id,
      hidden_in_app: !business_in_app_notifications_enabled?
    )
    notification.save if notification.valid?
  end

end
