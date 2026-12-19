# Devise のメール(確認・パスワード再設定など)。
# NAKAMA の登録・再送・再設定の画面から送るときだけ、件名・差出人表示名・本文・リンク先を NAKAMA 向けにする。
# NAKAMA 向けのときは送信元と経路も他の NAKAMA 通知と同じ(BusinessMail::SenderConfig.headers)。
# 音楽側の画面から送るときは、件名・本文はそのままで送信元・Reply-To・経路を MusicMail::SenderConfig にする
# (無効時は従来どおり Devise.mailer_sender・共通の SMTP 設定)。学習・歌声の画面から送るメールは従来どおり。
class Public::Mailer < Devise::Mailer
  BUSINESS_BRAND = :business
  MUSIC_BRAND = :music
  # Customer#send_devise_notification が opts に入れるキー。メールのヘッダーにはしない。
  BRAND_OPTION = :brand
  BUSINESS_SUBJECTS = {
    confirmation_instructions: "【NAKAMA】メールアドレスの確認",
    reset_password_instructions: "【NAKAMA】パスワードの再設定"
  }.freeze
  BRANDED_NOTIFICATIONS = BUSINESS_SUBJECTS.keys.freeze

  helper_method :expiry_hours_label

  def confirmation_instructions(record, token, opts = {})
    super(record, token, apply_brand(:confirmation_instructions, opts))
  end

  def reset_password_instructions(record, token, opts = {})
    super(record, token, apply_brand(:reset_password_instructions, opts))
  end

  private

  # リンクの有効期限(Devise の設定値)を「24時間」のように表す。
  def expiry_hours_label(duration)
    "#{(duration / 1.hour).round}時間"
  end

  def apply_brand(action, opts)
    opts = opts.dup
    brand = opts.delete(BRAND_OPTION)&.to_sym
    return opts.merge(MusicMail::SenderConfig.mail_options) if brand == MUSIC_BRAND
    return opts unless brand == BUSINESS_BRAND

    sender_headers = BusinessMail::SenderConfig.headers(sender_address)
    # Devise は Reply-To に共通の送信元アドレスを入れるため、返信も From と同じ宛先に届くようにそろえる。
    opts.merge(sender_headers).merge(
      reply_to: sender_headers[:from],
      subject: BUSINESS_SUBJECTS.fetch(action),
      template_path: "public/mailer/business"
    )
  end

  # Devise.mailer_sender は「アドレスのみ」でも「表示名 <アドレス>」でもよいので、アドレスだけを取り出す。
  def sender_address
    sender = Devise.mailer_sender
    sender = sender.call if sender.respond_to?(:call)
    Mail::Address.new(sender.to_s).address
  end
end
