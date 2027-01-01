Rails.application.routes.draw do

  namespace :public do
    get 'lp/index'
    get 'stripe/success', to: 'stripe#success', as: :success_stripe
  end
  root to: 'public/homes#top'
  # 音楽側をホーム画面に追加したときのアイコン設定(/public 配下に置かず音楽ドメインの登録確認の対象外にする)。
  get 'manifest.webmanifest', to: 'public/app_manifests#show', as: :music_app_manifest

  # 成立楽曲ランキング(ログイン不要の公開ページ)。
  # /public 配下に置かず ensure_music_domain_access_for_public_routes! の対象外にする。
  get 'song_rankings', to: 'public/song_rankings#index', as: :public_song_rankings

  # オンボーディング
  get "onboarding/music", to: "onboardings#music", as: :onboarding_music
  get "onboarding/business", to: "onboardings#business", as: :onboarding_business
  patch "onboarding/complete", to: "onboardings#complete"

  get "onboarding/step1", to: "onboardings#step1", as: :onboarding_step1
  get "onboarding/step2", to: "onboardings#step2", as: :onboarding_step2
  get "onboarding/step3", to: "onboardings#step3", as: :onboarding_step3

  namespace :admin do
    get 'homes/top'
    get 'analytics', to: 'analytics#show'

    # アーティスト編集機能
    resources :customers, only: [:edit, :update] do
      # 会員状態「退会」の確認と確定(Customers::Withdrawal::Execute)。編集フォームで「退会」を選んで保存するとここへ進む。
      #   GET  /admin/customers/:customer_id/withdrawal/new 確認画面(状態は変えない)
      #   POST /admin/customers/:customer_id/withdrawal     確定
      resource :withdrawal, only: [:new, :create], controller: "customer_withdrawals"
      # メンバー一覧の「個別メッセージ」。相手との DM を開く(無ければ作る)だけで、本文は送らない。
      resource :direct_chat, only: [:create], controller: "direct_chats"
    end

    resources :communities do
      get :destroy_blocked, on: :member
      # 「有料機能を無料でお試し」。Businessコミュニティ専用で、コミュニティ詳細画面から操作する。
      resource :plan_trial, only: [:update], controller: "community_plan_trials"
    end
    resources :activities do
      # 運営所有アカウント(会員 ID 2〜10)のいいねを追加する。件数だけを受け取る。
      resources :favorite_additions, only: [:create], controller: "activity_favorite_additions"
    end
    resources :activity_comments
    resources :event_comments

    # メンバー一覧から選んだ会員への名前入り一括メール。作成(compose)→確認(preview)→送信(create)。
    # 会員 ID は POST で受け取る(件数が多いと URL に収まらないため)。
    resources :bulk_mails, only: [:index, :show, :create] do
      collection do
        post :compose
        post :preview
      end
    end

    # 宛先エラーが続いたアドレスへの案内メール配信停止の一覧と解除(MailDeliverySuppressions)。
    resources :mail_delivery_suppressions, only: [:index] do
      patch :release, on: :member
    end

    # ご意見・ご相談BOX（運営による投稿確認・対応状況/メモ更新）
    resources :customer_feedbacks, only: [:index, :show, :update]

    # イベント機能
    resources :events do
      post "deadline_reminder_preview", on: :member
      post "deadline_reminder_preview" => "events#new_deadline_reminder_preview", on: :collection
      resources :songs, only: [:create, :destroy]
      delete "delete" => "events#delete"
    end

    # 歌唱シーズンランキング管理
    resources :singing_ranking_seasons, except: [:destroy] do
      post :ensure_current, on: :collection
      post :aggregate, on: :member
    end

    # Recap Movie 管理ダッシュボード
    namespace :singing do
      resources :recap_movies, only: [:index, :show] do
        member do
          post :regenerate
        end
        collection do
          post :generate_yearly_batch
          get  :preview_yearly_batch
          get  :health
          post :run_auto_retries
          post :run_cleanup
          post :run_storage_repair
        end
      end

      resources :recap_movie_batch_executions, only: [:show] do
        member do
          post :retry_failures
        end
      end

      resources :recap_movie_batch_failures, only: [] do
        member do
          post :retry
        end
      end
    end
  end
  
  namespace :public do
    get 'homes/top'
    get 'homes/about'

    # ランディングページ
    get 'lp', to: 'lp#index'
    get 'lp/singing', to: 'lp#singing', as: :singing_lp
    get 'singing_performance_diagnosis', to: 'singing_performance_diagnoses#show'

    # サブスク
    post '/webhooks/stripe', to: 'webhooks#stripe'
    post 'checkout/:plan', to: 'stripe#create_checkout', as: :checkout
    post '/portal', to: 'stripe#portal'

    # 特定商取引法、プライバシーポリシー、利用規約
    get 'legal', to: 'pages#legal'
    get 'terms', to: 'pages#terms'
    get 'privacy', to: 'pages#privacy'

    # アーティスト関連
    resources :customers, only: [:index,:show,:edit,:update] do
      member do
        get "mypage/edit_password", :to =>"customers#edit_password"
        put "mypage/password", :to => "customers#update_password"
      end
      resource :relationships, only: [:create, :destroy]
      get 'followings' => 'relationships#followings', as: 'followings'
      get 'followers' => 'relationships#followers', as: 'followers'
    end

    # 演奏実績ランキング(ログイン中の music ユーザー向け。既存「演奏実績」と同一定義で集計)
    get "performance_rankings", to: "performance_rankings#index"

    # 活動報告機能
    resources :activities do
      post "preview", on: :collection
      resource :favorites, only: [:create, :destroy]
      resources :comments, only: [:create, :destroy]
      resources :reactions, only: [:create], controller: "activity_reactions"
    end

    # イベント機能
    resources :events do
      member do
        get "copy" => "events#copy"
        get "mention_candidates" => "events#mention_candidates"
        get "performance_list" => "events#performance_list"
        post "deadline_reminder_preview"
      end
      post "deadline_reminder_preview" => "events#new_deadline_reminder_preview", on: :collection
      post "join" => "events#join"
      delete "delete" => "events#delete"
      get "join_confirm" => "events#join_confirm"
      # 演奏経験者へのエントリー依頼メール送信(new=確認画面, create=送信)。
      resources :entry_invitations, only: [:new, :create]
      # 当日受付の集金チェック票(一覧と、会員1人分の集金済み/未集金の切り替え)。
      resources :payment_checks, only: [:index, :update], param: :customer_id, controller: "event_payment_checks"
      # メンバーリスト(集金用)。show=金額の確認・編集画面、create=その金額で .xlsx を出力(何も保存しない)。
      resource :member_payment_list, only: [:show, :create], controller: "event_member_payment_lists"
      # タイムスケジュール作成。show=時間設定と進行表のプレビュー、download=同じ設定の .xlsx、
      # lineup=編集中の内容で描き直した「出演順・メンバー」一覧(予定時刻)。どれも何も保存しない。
      resource :time_schedule, only: [:show], controller: "event_time_schedules" do
        get :download
        get :lineup
      end
      resources :songs, only: [:create, :destroy, :show] do
        # 楽曲の「応援する📣」(登録・取消)。
        resource :cheer, only: [:create, :destroy], controller: "song_cheers"
      end
      # バンド出演枠(バンド名・パートごとの固定担当者・出演曲)。
      resources :bands, only: [:index, :new, :create, :edit, :update, :destroy], controller: "event_bands" do
        # バンド単位の「このバンドを応援する📣」(登録・取消)。編集権限は不要で、曲への応援と同じ条件で受け付ける。
        resource :cheer, only: [:create, :destroy], controller: "event_band_cheers"
      end
      resources :requests, only: [:create, :destroy] do
        post "preview" => "requests#preview", on: :collection
      end
    end

    # 自己申告の演奏可能曲(customer_song_parts)。常にcurrent_customer自身の登録のみを
    # 扱うため、URLにcustomer_idを含めずcurrent_customer基準で完結させる。
    resources :customer_song_parts, only: [:create, :destroy]

    # 通知機能
    get "sw.js", to: "service_workers#show", as: :service_worker, format: false
    resource :push_subscription, only: [:create, :update, :destroy]
    resources :notifications, only: :index do
      # ホーム画面アイコンの未読バッジを取り直す(music/app_badge.js)。
      get :unread_count, on: :collection
    end

    # ご意見・ご相談BOX（ログインユーザーの意見・要望・相談投稿と自分の送信履歴）
    resources :customer_feedbacks, only: [:index, :new, :create]

    # マッチング〜チャット機能
    resources :matchings, only: [:index]
    resources :chat_rooms, only: [:create, :show] do
      get "community_show/:id" => "chat_rooms#community_show", on: :collection, as: :community_show
      post "community_create" => "chat_rooms#community_create", on: :collection
      get "mention_candidates" => "chat_rooms#mention_candidates", on: :member
      get "community_mention_candidates" => "chat_rooms#community_mention_candidates", on: :collection
      get "search" => "chat_rooms#search", on: :member
      get "pins" => "chat_rooms#pins", on: :member
    end
    resources :chat_messages, only: [:create, :update] do
      post "community_create" => "chat_messages#community_create", on: :collection
      post "preview" => "chat_messages#preview", on: :collection
      get "thread" => "chat_messages#thread", on: :member
      post "thread_reply" => "chat_messages#thread_reply", on: :member
      post "pin" => "chat_messages#pin", on: :member
      delete "pin" => "chat_messages#unpin", on: :member
    end

    # コミュニティ機能
    resources :communities do
      get :destroy_blocked, on: :member
      delete "leave" => "communities#leave"
      get "new/mail" => "communities#new_mail"
      get "send/mail" => "communities#send_mail"
      resource :permits, only: [:create, :destroy]
      resource :community_customers, only: [:create, :destroy]
      resources :song_templates, only: [:create, :destroy]
    end
    get "communities/:id/permits" => "communities#permits", as: :permits
  end

  # 顧客(アーティスト)用
  devise_for :customers, controllers: {
    registrations: "public/registrations",
    sessions: 'public/sessions',
    passwords: 'public/passwords',
    confirmations: 'public/confirmations',
    tracks: 'public/tracks',
  }

  devise_scope :customer do
    get "verify", :to => "public/registrations#verify"

    %i[singing business learning].each do |domain_name|
      get  "#{domain_name}/sign_in",      to: "#{domain_name}/sessions#new",         as: :"new_#{domain_name}_customer_session"
      post "#{domain_name}/sign_in",      to: "#{domain_name}/sessions#create",      as: :"#{domain_name}_customer_session"
      get  "#{domain_name}/sign_up",      to: "#{domain_name}/registrations#new",    as: :"new_#{domain_name}_customer_registration"
      post "#{domain_name}/sign_up",      to: "#{domain_name}/registrations#create", as: :"#{domain_name}_customer_registration"
      get  "#{domain_name}/password/new", to: "#{domain_name}/passwords#new",        as: :"new_#{domain_name}_customer_password"
      post "#{domain_name}/password",     to: "#{domain_name}/passwords#create",     as: :"#{domain_name}_customer_password"
    end

    # NAKAMA の確認メール・パスワード再設定メールのリンク先。別のブラウザで開いても NAKAMA の画面で続けられるようにする。
    get   "business/confirmation/new", to: "business/confirmations#new",    as: :new_business_customer_confirmation
    get   "business/confirmation",     to: "business/confirmations#show",   as: :business_customer_confirmation
    post  "business/confirmation",     to: "business/confirmations#create"
    get   "business/password/edit",    to: "business/passwords#edit",       as: :edit_business_customer_password
    patch "business/password",         to: "business/passwords#update"
    put   "business/password",         to: "business/passwords#update"
  end

  # 管理者用
  devise_for :admin, skip: [:registrations, :passwords, :confirmations], controllers: {
    sessions: "admin/sessions"
  }

  devise_scope :admin do
    patch "approval", :to => "admin/customers#approval"
    delete "purge", :to => "admin/customers#purge"
  end

  # BeMyStyle アカウントの退会(全サービス共通)。音楽ドメインの利用登録を求める /public 配下には置かない。
  #   GET  /account/withdrawal/new      確認画面
  #   POST /account/withdrawal          確定(GET では退会しない)
  #   GET  /account/withdrawal/complete 完了画面(ログアウト後)
  scope :account, module: :accounts, as: :account do
    resource :withdrawal, only: [:new, :create] do
      get :complete
    end
  end

  # =====================
  # BUSINESS（新規）
  # =====================
  namespace :business do
    root to: 'homes#top'
    get  "join", to: "joins#show", as: :join
    post "join", to: "joins#create"

    post 'checkout/:plan', to: 'stripe#create_checkout', as: :checkout
    post '/portal', to: 'stripe#portal'
    get 'stripe/success', to: 'stripe#success', as: :success_stripe

    # ユーザー
    resources :customers, only: [:show, :edit, :update] do
      resource :relationships, only: [:create, :destroy]
    end

    # 投稿
    resources :posts do
      resources :messages, only: [:create, :destroy]
      resource :like, only: [:create, :destroy]
    end

    get "timeline", to: "posts#timeline"
    # 使い方(ログイン前から閲覧できる。会員データは出さない)
    get "help", to: "helps#show", as: :help

    resources :notifications, only: [:index] do
      # ホーム画面アイコンの未読バッジを、アプリに戻ったときに取り直す(business/app_badge.js)。
      get :unread_count, on: :collection
    end
    # ホーム画面に追加したときの Web アプリの設定。
    get "manifest.webmanifest", to: "app_manifests#show", as: :app_manifest
    # Web Push: Service Worker と、この端末の購読の登録・解除。
    get "sw.js", to: "service_workers#show", as: :service_worker, format: false
    resource :push_subscription, only: [:create, :destroy]
    # 個別メッセージ。始められるのは運営者(Business::DirectMessages::Policy)、受け取った人は返信できる。
    resources :direct_messages, path: "messages", only: [:index, :show, :create] do
      resources :messages, controller: "direct_message_posts", only: [:create]
    end
    # 本人の通知設定(メール・画面内)。URL に会員 ID を含めず、常にログイン中の本人の設定を読み書きする。
    resource :notification_setting, only: [:show, :update]

    resources :projects do
      member do
        get :destroy_confirmation
        post :join
        delete :leave
        delete :cancel_request
        get :members
      end

      # スレッド指定の無い旧導線。投稿は「全体トーク」へ送る。
      resources :project_chats, only: [:create, :destroy]
      resources :threads, controller: "project_threads" do
        resources :project_chats, only: [:create, :destroy] do
          # リアクションの付け外し・切り替え(1人1投稿1種類)。
          # show: 誰がどのリアクションを付けたかの一覧(スレッドと同じ閲覧権限)。
          resource :reaction, controller: "project_chat_reactions", only: [:show, :update]
        end
        resource :pin, controller: "project_thread_pins", only: [:create, :destroy]
        # 設定を引き継いだ新規作成フォーム(保存は create。作成先はこのプロジェクトだけ)。
        get :copy, on: :member
        # 自分の既読位置(どの投稿まで読んだか)を進める。
        resource :read, controller: "project_thread_reads", only: [:update]
      end
      # スレッドへのリンク付きの案内(作成・取消はスレッドを固定できる人だけ)。
      resources :announcements, controller: "project_announcements", only: [:new, :create, :destroy]
      # 投稿の @メンション候補(このプロジェクトの参加者)。
      get :mention_candidates, to: "project_mention_candidates#index", on: :member
      resources :join_requests, controller: "project_join_requests", only: [] do
        member do
          post :approve
          delete :reject
        end
      end
      resources :access_suspensions, controller: "project_access_suspensions", only: [:create, :destroy]
      # プライベートへの変更・プライベートからの変更の確認画面(編集フォームから進む)。
      resource :visibility, controller: "project_visibilities", only: [:edit, :update]
      # プライベートプロジェクトの招待リンクの発行・無効化(システム管理者・親コミュニティのオーナー)。
      resource :invitation_link, controller: "project_invitation_links", only: [:show, :create, :destroy]
    end

    # 招待リンクの受け入れ。?token= で開くとトークンをセッションへ移さずにリンク ID だけを持ち、トークンの無い URL へ移る。
    resource :project_invitation, only: [:show] do
      post :accept
    end

    # 動画・音声の添付のアップロード(ブラウザから保存先へ直接送る。:id は ActiveStorage の signed_id)。
    resources :media_uploads, only: [:create, :destroy], constraints: { id: %r{[^/]+} }

    # タイムライン / プロジェクトチャットの添付ファイル配信(閲覧権限を確認して短時間有効な URL へ転送)。
    # media_status: 投稿した動画・音声の確認(検証)が済んだかどうか。済んでいれば差し替える表示を返す。
    resources :chat_attachments, only: [:show] do
      get :media_status, on: :member
    end

    resources :communities do
      get :destroy_confirmation, on: :member
      get :destroy_blocked, on: :member
      delete "leave" => "communities#leave"

      get "new/mail" => "communities#new_mail"
      get "send/mail" => "communities#send_mail"
      resource :permit, only: [:create, :destroy]
      resource :community_customers, only: [:create, :destroy]
      resources :access_suspensions, controller: "community_access_suspensions", only: [:create, :destroy]
      resource :plan_trial, only: [:update], controller: "community_plan_trials"
      # プロジェクトの作成導線。作成できる人(運営者・Core プラン以上の参加者)はコミュニティの編集権限より広いため、
      # 編集画面とは別の管理画面にする。
      resource :project_management, only: [:show], controller: "community_project_managements"
      resources :community_posts
    end

    get "communities/:id/permits" => "communities#permits", as: :permits
  end

  namespace :singing do
    root to: "homes#top"

    # 外部LP → Stripe Checkout 直接遷移（認証不要）
    # success は :plan より先に定義してルート衝突を防ぐ
    get 'checkout/success', to: 'checkout#success', as: :checkout_success
    get 'checkout/:plan',   to: 'checkout#redirect', as: :lp_checkout,
        constraints: { plan: /light|core|premium/ }

    resources :diagnoses, only: [:index, :new, :create, :show] do
      member do
        get :newly_awarded_badges
      end
    end
    get "share_images/:token", to: "share_images#public_show", as: :public_share_image
    resource :share_image, only: [:show] do
      post :capture
    end
    resource :ai_challenge_progress, only: [:update]
    resources :rankings, only: [:index]
    resources :ranking_seasons, only: [:index, :show]
    resources :season_histories, only: [:index]
    resources :notifications, only: [:index]
    resource :memory_album, only: [:show]
    resource :coach_letter, only: [:show]
    get  'growth_feed',  to: 'growth_feeds#index',   as: :growth_feed
    get  'challenges',   to: 'challenges#index',      as: :challenges
    post 'cheer_reactions', to: 'cheer_reactions#create', as: :cheer_reactions
    get  'cheers', to: 'cheers#index', as: :cheers
    resources :badges, only: [:index] do
      collection do
        get :growth_circle
        get :timeline
        get :monthly_wrapped
        get :yearly_rewind
        get :year_recap
        get  :recap_movie_preview
        get  :recap_movie
        get  :recap_movie_status
        post :recap_movie_request
      end
      member do
        patch :pin
        patch :unpin
      end
    end
    resources :recap_movies, only: [:index, :show] do
      collection do
        post :request_generation
      end
      member do
        post  :track_share
        post  :request_regeneration
        post  :generate_share_link
        patch :update_share_visibility
      end
    end
    get "recap_movies/share/:share_token", to: "public_recap_movies#show", as: :public_recap_movie_share
    resources :users, only: [:index, :show, :edit, :update] do
      resource :profile_reaction, only: [:create]
    end
    get  "join", to: "joins#show",   as: :join
    post "join", to: "joins#create"

    resources :battles, only: [:create, :show] do
      collection do
        get  "join/:token", action: :join, as: :join
        post "join/:token", action: :accept, as: :accept
      end
    end
  end

  namespace :learning do
    root to: "dashboards#show"
    get  "join", to: "joins#show", as: :join
    post "join", to: "joins#create"

    # 学校導入導線ページ（認証不要）
    get  "school",        to: "pages#school",        as: :school
    get  "guide",         to: "pages#guide",          as: :guide
    get  "apply",         to: "pages#apply",          as: :apply
    post "apply",         to: "pages#create_apply",   as: :create_apply
    get  "student-start", to: "pages#student_start",  as: :student_start

    resource :dashboard, only: :show, controller: :dashboards
    resource :teacher_dashboard, only: :show, controller: :teacher_dashboards do
      get :export_csv, on: :collection
    end
    resources :notifications, only: :index do
      post :persist_preview, on: :collection
    end
    resources :auto_reminders, only: :index
    resource :notification_settings, only: [:edit, :update], controller: :notification_settings
    get "line/connect", to: "line_connections#connect", as: :line_connect
    post "line/webhook", to: "line_connections#webhook", as: :line_webhook
    # 開発確認用の仮callback。本番のLINEユーザーID保存は webhook 経由に寄せる。
    get "line/callback", to: "line_connections#callback", as: :line_callback
    get "portal/:token", to: "student_portals#show", as: :student_portal
    post "portal/:token/complete_tutorial", to: "student_portals#complete_tutorial", as: :student_portal_complete_tutorial
    resources :assignments, only: [:index, :show, :create] do
      patch :approve_review, on: :member
      patch :request_revision, on: :member
      post :bulk_reminder, on: :member
    end
    resources :line_message_templates, except: [:show, :destroy]
    resources :followup_line_messages, only: :create
    resources :school_groups
    resources :students do
      collection do
        post :bulk_line_message, to: "bulk_line_messages#create"
      end
      member do
        post :send_portal_mail
      end
      resource :line_connection, only: [:show, :create], controller: :line_connections
      resource :line_message, only: :create, controller: :line_messages
      resource :line_test_message, only: :create, controller: :line_test_messages
      resources :student_trainings, only: [:index, :create] do
        collection do
          patch :reorder
        end
      end
      resources :progress_logs, only: [:new, :create]
    end
    resources :training_masters, except: :show
    resources :student_trainings, only: [:edit, :update, :destroy] do
      member do
        patch :mark
      end
    end
    resources :progress_logs, only: [:index, :edit, :update, :destroy]
    resources :bands
    resources :band_trainings, except: :show do
      member do
        patch :mark
      end
    end
  end

  # For details on the DSL available within this file, see
  # https://guides.rubyonrails.org/routing.html
end
