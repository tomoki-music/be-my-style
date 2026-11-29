# リクエストの間だけ持つ値。リクエストごとに Rails が自動で初期化する。
class Current < ActiveSupport::CurrentAttributes
  # Devise のメール(確認・パスワード再設定)を、どのサービスの案内として送るか。
  # 共通アカウントのため会員の所属からは決められず、メールを送る画面(登録・再送・再設定)の側で決める。
  attribute :devise_mail_brand
end
