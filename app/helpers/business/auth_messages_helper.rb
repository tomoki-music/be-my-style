# NAKAMA の確認メール・パスワード再設定のリンクを開いたときの失敗を、利用者に通じる言葉で案内する。
# (Devise の既定の文言は「パスワード確認用トークン は不正な値です」のように仕組みの名前が出るため)
module Business::AuthMessagesHelper
  def business_auth_error_messages(resource)
    resource.errors.map do |error|
      case [error.attribute, error.type]
      in [:email, :already_confirmed]
        "このメールアドレスは確認済みです。ログインしてご利用ください。"
      in [:email, :confirmation_period_expired]
        "確認用リンクの有効期限が切れています。下のフォームから確認メールを再送してください。"
      in [:confirmation_token, _]
        "確認用リンクが無効です。最新の確認メールのリンクを開くか、下のフォームから確認メールを再送してください。"
      in [:reset_password_token, :expired]
        "再設定用リンクの有効期限が切れています。もう一度パスワード再設定のメールを送ってください。"
      in [:reset_password_token, _]
        "再設定用リンクが無効です。最新のメールのリンクを開くか、もう一度パスワード再設定のメールを送ってください。"
      else
        error.full_message
      end
    end.uniq
  end
end
