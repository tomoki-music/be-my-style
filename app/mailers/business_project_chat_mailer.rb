# Business スレッド投稿の通知メール(Business::ProjectThreads::NotifyPost が作った通知1件につき1通)。
# 後から送るため、引数は通知 ID だけにして送信時に読み直す。通知は投稿・スレッド・プロジェクト・宛先・投稿者の
# 削除と一緒に消えるので、見つからなければ送らない(例外にしない)。宛先の参加資格・メール受信設定も送信時に確かめ直す。
class BusinessProjectChatMailer < ApplicationMailer
  # 送信元と経路は他の NAKAMA 通知と同じ(BusinessMail::SenderConfig.headers を mail に渡す)。
  default from: MailFrom.business

  MAIL_SUBJECTS = {
    reply: "プロジェクトのスレッドであなたのメッセージに返信がありました",
    mention: "プロジェクトのスレッドであなたがメンションされました",
    post: "参加中のプロジェクトに新しいコメントが届きました！"
  }.freeze

  def thread_post_mail
    notification = Notification.unscoped.find_by(id: params[:notification_id], action: "project_message")
    @project_chat = notification&.project_chat
    @project_thread = @project_chat&.project_thread
    @project = @project_chat&.project
    @recipient = notification&.visited
    @poster = notification&.visitor
    return if [@project_chat, @project_thread, @project, @recipient, @poster].any?(&:nil?)

    require_notifiable_customer(@recipient)
    return unless @recipient.business_email_notifications_enabled? && @recipient.business_project_notification_recipient?(@project)

    url_options = Rails.application.config.x.business_share_url_options
    @poster_name = @poster.is_deleted? ? ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL : @poster.name
    @thread_url = business_project_thread_url(@project, @project_thread, anchor: "post-project_chat-#{@project_chat.id}", **url_options)
    @business_mypage = business_customer_url(@recipient, **url_options)
    # 返信・メンションされた投稿も通知は1件だけ。メールは件名・書き出しで分かるようにする(優先は 返信 > メンション > 通常)。
    @kind = @project_chat.notification_kind_for(@recipient)
    subject = MAIL_SUBJECTS.fetch(@kind)
    mail(to: @recipient.email, subject: subject, **BusinessMail::SenderConfig.headers)
  end

  # スレッドの案内(Business::ProjectAnnouncements::Notify が作った通知1件につき1通)。送信時に読み直し、
  # 案内・案内先のスレッドが消えていたら送らない。宛先の参加資格・メール受信設定も送信時に確かめ直す。
  # 本文にはスレッド名と案内のひとことだけを載せ、投稿の内容は載せない。
  def thread_announcement_mail
    notification = Notification.unscoped.find_by(id: params[:notification_id], action: Notification::BUSINESS_PROJECT_ANNOUNCEMENT_ACTION)
    @announcement = notification&.project_announcement
    @project_thread = @announcement&.project_thread
    @project = @announcement&.project
    @recipient = notification&.visited
    @sender = notification&.visitor
    return if [@announcement, @project_thread, @project, @recipient, @sender].any?(&:nil?)

    require_notifiable_customer(@recipient)
    return unless @recipient.business_email_notifications_enabled? && @recipient.business_project_notification_recipient?(@project)

    url_options = Rails.application.config.x.business_share_url_options
    @sender_name = @sender.is_deleted? ? ApplicationHelper::WITHDRAWN_CUSTOMER_LABEL : @sender.name
    @thread_url = business_project_thread_url(@project, @project_thread, **url_options)
    @business_mypage = business_customer_url(@recipient, **url_options)
    mail(to: @recipient.email, subject: "参加中のプロジェクトでスレッドが案内されました", **BusinessMail::SenderConfig.headers)
  end
end
