# ビジネス通知メールの送信元切り替え（info@be-my-style.jp / XServer）

ビジネス（NAKAMA）の通知メールだけを、Gmail SMTP から XServer SMTP（`info@be-my-style.jp`）に切り替える手順です。
コードは `BUSINESS_MAIL_SENDER_ENABLED="true"` を設定するまで何も変えません。マージしただけでは送信元は変わりません。

## 対象と対象外

NAKAMA のメールは、すべて `BusinessMail::SenderConfig.headers` を `mail` に渡して送信元・経路を決めます。有効時は `NAKAMA運営事務局 <info@be-my-style.jp>` + XServer SMTP、無効時・設定不足時は表示名だけ NAKAMA運営事務局 で従来のアドレス・Gmail 経路です。NAKAMA のメールを新しく足すときも `headers` を使ってください（使わないと共通の Gmail 経路になります）。

| 通知 | 呼び出し元 | Mailer#メソッド | 送り方 | 送信元・経路 |
|------|-----------|-----------------|--------|--------------|
| 投稿へのいいね | `Business::LikesController` | `CustomerMailer#like_post_mail` | deliver_later | NAKAMA（XServer） |
| 投稿へのコメント | `Business::CommentsController` / `MessagesController` | `CustomerMailer#comment_post_mail` | deliver_later | NAKAMA（XServer） |
| フォロー | `Business::RelationshipsController` | `CustomerMailer#business_follow_mail` | deliver_later | NAKAMA（XServer） |
| コミュニティ参加申請 | `Business::PermitsController` | `CustomerMailer#business_request_mail` | deliver_later | NAKAMA（XServer） |
| コミュニティ参加承認 | `Business::CommunityCustomersController` | `CustomerMailer#business_accept_mail` | deliver_later | NAKAMA（XServer） |
| プロジェクト作成 | `Business::ProjectsController` | `CustomerMailer#business_project_created_mail` | deliver_later | NAKAMA（XServer） |
| プロジェクト参加 | `Business::Memberships::NotifyProjectJoined` | `CustomerMailer#business_project_joined_mail` | deliver_later | NAKAMA（XServer） |
| スレッド投稿（旧ジョブ用） | 新規登録なし（更新前のキュー用） | `CustomerMailer#business_project_chat_mail` | deliver_later | NAKAMA（XServer） |
| スレッド投稿・メンション | `Notification` の after_create_commit（`Business::ProjectThreads::NotifyPost`） | `BusinessProjectChatMailer#thread_post_mail` | deliver_later | NAKAMA（XServer）※2026-11-29 まで Gmail |
| 個別メッセージ | `Notification` の after_create_commit（`Business::DirectMessages::Notify`） | `BusinessDirectMessageMailer#new_message_mail` | deliver_later | NAKAMA（XServer）※2026-11-29 まで Gmail |
| NAKAMA の登録確認・確認メール再送 | `Business::RegistrationsController` / `ConfirmationsController`（`BusinessDeviseMailBrand`） | `Public::Mailer#confirmation_instructions` | Devise 既定（その場で送信） | NAKAMA（XServer）、Reply-To も From と同じ ※2026-11-29 まで Gmail |
| NAKAMA のパスワード再設定 | `Business::PasswordsController`（`BusinessDeviseMailBrand`） | `Public::Mailer#reset_password_instructions` | Devise 既定（その場で送信） | 同上 |
| プロジェクト参加申請・承認 | `Business::ProjectsController` / `ProjectJoinRequestsController` | なし（画面内通知のみ） | - | - |
| 音楽側の登録確認・再送・パスワード再設定 | 音楽側の Devise 画面 | `Public::Mailer`（brand なし） | Devise 既定 | 従来どおり（Devise.mailer_sender・Gmail） |
| メール変更・パスワード変更・アカウントロック解除 | Devise | `Public::Mailer`（brand なし） | Devise 既定 | 従来どおり（NAKAMA 画面からでも共通の案内） |
| 音楽（MMM）の通知、締め切りリマインド、エントリー依頼、学習、管理者通知、管理画面の一括メール、`ContactMailer` | - | - | - | 従来どおり（共通の Gmail SMTP 設定） |

- NAKAMA 経由かどうか: 通知は Mailer ごとに固定。Devise のメールは NAKAMA の登録・再送・再設定の画面で `Current.devise_mail_brand = :business` が入ったときだけ（`Customer#send_devise_notification` → `Public::Mailer`）。同じアカウントでも、音楽側の画面から送れば音楽側の送信設定になる。
- 実装: `app/services/business_mail/sender_config.rb`（`headers`）。
- 共通の `config.action_mailer.smtp_settings`（Gmail）に、ビジネス通知のときだけ XServer の値をメール単位で上書きします（`delivery_method_options`）。
- 宛先・件名・本文・送信条件・`deliver_later` の実行方式は変更していません。`Reply-To` はもともと設定されていないため、付けていません（返信は `info@be-my-style.jp` に届きます）。

## 現状の送信経路（調査結果）

- 本番の ActionMailer: `config/environments/production.rb` で `smtp.gmail.com:587`（STARTTLS、`openssl_verify_mode: 'none'`）を使用。認証情報は `Rails.application.credentials.gmail[:user_name]` / `[:password]`。
- `ApplicationMailer` の `default from` は `管理人より<from@example.com>`（Devise 以外の共通・学習・管理者向けメールが使う）。音楽の通知は `BeMyStyle運営事務局`、ビジネスの通知は `NAKAMA運営事務局` の表示名にしている（`app/mailers/mail_from.rb`）。Gmail SMTP は From を認証アカウントのアドレスに書き換えるため、受信者には Gmail アドレスが送信元として表示されていると考えられます。
- Devise の `mailer_sender` も `credentials.gmail[:user_name]`。
- 旧 Gmail アドレスの用途: SMTP 認証ユーザー（credentials 経由）、Devise の送信元（同じ値）、Gmail による書き換え後の実質的な From。コードに直接書かれているのは、歌声の登録画面のお問い合わせ先の文言（`app/controllers/singing/registrations_controller.rb`）だけで、通知の宛先には使われていません（管理者通知の宛先は DB の `Admin#email`）。
- ジョブ: 本番の `queue_adapter` は未設定（Rails 既定の `:async`）。ビジネス通知はすべて `deliver_later` で、Puma ワーカー内で送信されます。そのため ENV は Puma プロセスの値を使い、変更後は Puma の再起動が必要です。

## 公開 DNS で確認できたこと（2026-11-09 時点）

| 項目 | 値 | 判断 |
|------|----|------|
| NS | `ns1〜ns5.xserver.jp` | DNS は XServer で管理 |
| MX | `0 be-my-style.jp.`（A: 85.131.213.105） | XServer で受信する構成 |
| SPF | `v=spf1 +a:sv16724.xserver.jp +a:be-my-style.jp +mx include:spf.sender.xserver.jp ~all` | XServer からの送信は許可済み |
| DKIM | `default._domainkey.be-my-style.jp` に公開鍵あり | XServer の DKIM が有効と思われる（署名が実際に付くかは受信テストで確認） |
| DMARC | `_dmarc.be-my-style.jp` に **レコードなし** | 未設定 |
| SMTP | `sv16724.xserver.jp:465` は接続開始時から TLS、証明書 `CN=*.xserver.jp` の検証 OK | 465 番で使える |

## 本番に入れる設定（値はここに書かない）

既存の本番シークレットのうち、ENV で渡しているもの（`OPENAI_API_KEY` など）と同じく、Puma の systemd で渡します。
パスワードは `systemctl show` で他のユーザーから見えないよう、権限 600 の `EnvironmentFile` に置くことを推奨します。

| 設定名 | 用途 | 必須 |
|--------|------|------|
| `BUSINESS_MAIL_SENDER_ENABLED` | `true`（厳密一致）のときだけ切り替える。切り戻しはこれを外す | 必須 |
| `BUSINESS_SMTP_ADDRESS` | XServer サーバーパネルの SMTP ホスト名（現状 `sv16724.xserver.jp` と思われる。サーバーパネルで要確認） | 必須 |
| `BUSINESS_SMTP_PORT` | 省略時 465（接続開始時から TLS）。587 を指定すると STARTTLS 必須 | 任意 |
| `BUSINESS_SMTP_USER_NAME` | SMTP 認証ユーザー（XServer のメールアカウント名 = メールアドレス） | 必須 |
| `BUSINESS_SMTP_PASSWORD` | 上記メールアカウントのパスワード | 必須 |

- `ENABLED=true` でも必須値が空（空文字・空白だけを含む）なら、通知を止めずに従来の Gmail 経路で送り、欠けた**キー名だけ**を `[BusinessMail::SenderConfig]` の warn ログに出します。
- 証明書は検証します（`openssl_verify_mode: "peer"`）。ホスト名は証明書と一致する `sv*****.xserver.jp` を使ってください（独自ドメインのホスト名だと検証に失敗します）。

## 本番切り替え手順

### 1. XServer 側の確認（サーバーパネル）

1. 「メール」→「メールアカウント設定」→ ドメイン `be-my-style.jp` を選び、`info@be-my-style.jp` があるか確認する。無ければ作成する。容量・パスワードを控える（パスワードは共有しない）。
2. 同じ画面の「メールソフト設定」（または「アカウント情報」の「サーバー情報」）で、SMTP サーバー（ホスト名）とポートを確認する。
3. 「メール」→「DKIM設定」で `be-my-style.jp` が「ON」になっているか確認する。
4. 「DNSレコード設定」→ `be-my-style.jp` で、MX と SPF（`include:spf.sender.xserver.jp`）、`default._domainkey` があることを確認する。
5. （推奨）DMARC を追加する。最初は監視だけの設定から始める:
   `_dmarc.be-my-style.jp TXT "v=DMARC1; p=none; rua=mailto:info@be-my-style.jp"`
   XServer の「DMARC設定」が使えるならそこから設定する。数週間レポートを見て問題がなければ `p=quarantine` を検討する。
6. 返信を受けるため、Webメール（またはメールソフト）で `info@be-my-style.jp` の受信箱にログインできること、外部（自分の Gmail など）から送ったメールが届くことを確認する。
7. 送信数の上限（XServer は 1 アカウントあたりの時間・日あたりの送信数に制限あり）を確認し、ビジネス通知の送信量が収まるか確認する。

### 2. コードのデプロイ

1. この PR をレビュー → main にマージ（自動デプロイ）。JST 02:00〜06:00 は EC2 が停止しているので避ける。
2. この時点では `BUSINESS_MAIL_SENDER_ENABLED` が無いので、挙動は変わらない。

### 3. 本番設定の追加（ユーザーが実施）

```bash
# 本番サーバー上。値は対話的に入力し、コマンド履歴に残さない。
sudo install -d -m 700 -o root -g root /etc/be-my-style
sudo install -m 600 -o root -g root /dev/null /etc/be-my-style/business_mail.env
sudo vi /etc/be-my-style/business_mail.env
#   BUSINESS_MAIL_SENDER_ENABLED=true
#   BUSINESS_SMTP_ADDRESS=<サーバーパネルのホスト名>
#   BUSINESS_SMTP_PORT=465
#   BUSINESS_SMTP_USER_NAME=<メールアカウント>
#   BUSINESS_SMTP_PASSWORD=<パスワード>

# Puma の Unit に EnvironmentFile を追加（drop-in）
sudo systemctl edit puma
#   [Service]
#   EnvironmentFile=/etc/be-my-style/business_mail.env

sudo systemctl daemon-reload
sudo systemctl restart puma
sudo systemctl status puma
sudo journalctl -u puma -n 50 --no-pager
```

値が入っているかは長さだけで確認する（値は出さない）:

```bash
puma_pid=$(sudo systemctl show puma --property=MainPID --value)
for k in BUSINESS_MAIL_SENDER_ENABLED BUSINESS_SMTP_ADDRESS BUSINESS_SMTP_PORT BUSINESS_SMTP_USER_NAME BUSINESS_SMTP_PASSWORD; do
  v=$(sudo cat /proc/$puma_pid/environ | tr '\0' '\n' | grep "^$k=" | cut -d= -f2-)
  echo "$k length=${#v}"
done
```

### 4. 自分宛てに 1 通送って確認

実ユーザーに送らないよう、自分の 2 アカウント（例: 自分のテスト用 Business アカウント A と B）の間で、**フォロー**（`business_follow_mail`）を 1 回だけ行うのが一番簡単です。A で B のプロフィールを開いてフォローすると、B のメールアドレスに 1 通届きます（B のマイページでメール通知（`confirm_mail`）がオンであること。すでにフォロー済みなら一度解除してからフォローする）。

受信側（Gmail の場合）で確認すること:

1. メールを開き「︙」→「メッセージのソースを表示」。
2. `From: NAKAMA運営事務局 <info@be-my-style.jp>`（日本語の表示名はエンコードされて表示される）。
3. 「SPF: PASS」「DKIM: 'PASS'（ドメイン be-my-style.jp）」「DMARC: 'PASS'」（DMARC 未設定なら表示なし）。
4. `Authentication-Results:` ヘッダーに `spf=pass smtp.mailfrom=be-my-style.jp`、`dkim=pass header.i=@be-my-style.jp`、（設定後は）`dmarc=pass` があること。
5. 迷惑メールフォルダに入っていないこと。
6. そのメールに返信し、`info@be-my-style.jp` の受信箱に届くこと。

あわせて、対象外のメールが変わっていないことを確認する（例: **音楽側の**パスワード再設定画面（`/customers/password/new`）から自分のアドレスで実行し、従来の送信元のままであること。NAKAMA の再設定画面（`/business/password/new`）からは info@be-my-style.jp で届く）。

ログ確認:

```bash
sudo journalctl -u puma -n 300 --no-pager | grep -i "BusinessMail::SenderConfig\|business_follow_mail\|Net::SMTP\|OpenSSL"
```

`設定不足のため従来の送信経路を使用` が出ていたら、表示されたキー名の値が空になっています。

### 5. 切り戻し

コードを戻す必要はありません。

```bash
sudo vi /etc/be-my-style/business_mail.env   # BUSINESS_MAIL_SENDER_ENABLED を削除、または false に
sudo systemctl restart puma
sudo journalctl -u puma -n 50 --no-pager
```

再起動後のビジネス通知は従来の Gmail 経路に戻ります。再起動前に積まれていた `deliver_later` のジョブは、`:async` のため Puma 再起動で失われます（従来と同じ制約）。DNS（SPF/DKIM）の設定は残しても Gmail 経路には影響しません。

## 音楽側（BeMyStyle）のメールも同じ経路に切り替える

`MusicMail::SenderConfig` が、音楽側の会員向けメールを `BeMyStyle運営事務局 <info@be-my-style.jp>`（Reply-To も同じ）+ XServer で送ります。
SMTP の認証情報は上の `BUSINESS_SMTP_*` をそのまま使い、新しい秘密値は増やしません。

- スイッチ: `MUSIC_MAIL_SENDER_ENABLED=true`（厳密一致）。`BUSINESS_SMTP_*` と同じ Puma の EnvironmentFile（puma.env）に1行足し、
  Puma を再起動する（`bms-set-secret` で入力）。新しい秘密値はない。アプリ直下の `.env` には入れない
  （cron の rails runner も読むが、cron には `BUSINESS_SMTP_*` が無いため）。
- 有効なのに `BUSINESS_SMTP_*` が欠けていると、個人の Gmail に戻さず `MusicMail::SenderConfig::MisconfiguredError` で送信を失敗させる。
  ログに `[MusicMail::SenderConfig] ... missing=<キー名>` が ERROR で出る（値は出さない）。登録・パスワード再設定の画面はエラーになる。
- 締め切りリマインドは cron の rails runner から送る。案内4種は専用経路（`ANNOUNCEMENT_*`、アプリ直下の `.env`）で送れるときは
  音楽側の設定を見ないため、cron でもこれまでどおり XServer・戻り先=bounce@ で送る。
- 対象: `CustomerMailer` の音楽通知（イベント参加・エントリー・リクエスト・メンション・活動報告・いいね・コメント・フォロー・個別/グループチャット・コミュニティ参加申請/承認・イベント企画）、
  `ContactMailer`（コミュニティのお知らせ）、案内4種（`AdminBulkMailer`・`EventDeadlineReminderMailer`・`EntryInvitationMailer`・イベント企画）、
  音楽側の画面（`Public::` の登録・確認の再送・パスワード再設定）から送る Devise のメール。
- 対象外: NAKAMA（`BUSINESS_MAIL_SENDER_ENABLED` のまま）、学習・歌声の画面からの Devise のメール、`LearningMailer`、`AdminNotificationMailer`、配送確認メール。
- 案内4種は `ANNOUNCEMENT_MAIL_SENDER_SCOPE=announcements` で設定がそろっていればそちら（戻り先=専用受信箱）を優先します。配信停止の判定・記録は変わりません。
- 切り戻し: `MUSIC_MAIL_SENDER_ENABLED` を外して Puma 再起動（cron 側も同様）。

## NAKAMA 専用の送信元（nakama@be-my-style.jp）に切り替える

NAKAMA のメール（上の「対象」すべて：通知・登録確認・パスワード再設定）を `NAKAMA運営事務局 <nakama@be-my-style.jp>` から、NAKAMA 専用の SMTP 認証で送ります。From と Reply-To はどちらも `nakama@be-my-style.jp` になります。

- `NAKAMA_MAIL_SENDER_ENABLED="true"`（厳密一致）で、下の必須値がそろったときだけ切り替わります。最優先で使われます。
- 無効のときは従来どおり（`BUSINESS_MAIL_SENDER_ENABLED` + `BUSINESS_SMTP_*` = `info@be-my-style.jp`、それも無効なら Gmail）。
- 有効なのに必須値が欠けているときは、`info@` や Gmail へ戻さず**送信をエラーにします**（音楽側 PR #307 と同じ方針）。欠けた**キー名だけ**を `[BusinessMail::SenderConfig]` の error ログに出します。
- `BUSINESS_SMTP_*` は音楽側（`MUSIC_MAIL_SENDER_ENABLED`）が共用しているため、**削除しないでください**。`BUSINESS_MAIL_SENDER_ENABLED` も切り戻し用に残して構いません。
- 案内4種・配信エラー自動停止（`ANNOUNCEMENT_*` / SenderRoute）は別設定のため影響しません。

| 設定名 | 用途 | 必須 |
|--------|------|------|
| `NAKAMA_MAIL_SENDER_ENABLED` | `true` のときだけ切り替える。切り戻しはこれを外す | 必須 |
| `NAKAMA_SMTP_ADDRESS` | XServer の SMTP ホスト名（`sv*****.xserver.jp`） | 必須 |
| `NAKAMA_SMTP_PORT` | 省略時 465。587 なら STARTTLS 必須 | 任意 |
| `NAKAMA_SMTP_USER_NAME` | `nakama@be-my-style.jp` のメールアカウント | 必須 |
| `NAKAMA_SMTP_PASSWORD` | 上記アカウントのパスワード | 必須 |

手順: XServer で `nakama@be-my-style.jp` を作成 → 本番の `EnvironmentFile`（権限 600）に上記を追加 → Puma 再起動 → 自分宛てに NAKAMA のパスワード再設定などを 1 通送り、From・Reply-To・SPF/DKIM を確認。

## 未確認事項

- `info@be-my-style.jp` のメールボックスが作成済みか、パスワード、XServer の送信数上限。
- 実際の SMTP ホスト名（SPF に `sv16724.xserver.jp` があるので同じサーバーと推定）。
- DKIM 署名が実際に付くか（DNS に公開鍵はある）。
- 本番 Puma の systemd Unit で、既存の ENV をどの方法（`Environment=` か `EnvironmentFile=`）で渡しているか。上の手順は drop-in で追加する前提。
- 本番 EC2 から `sv16724.xserver.jp:465` へ外向きに接続できるか（AWS は通常 25 番だけを制限。セキュリティグループ・NACL の outbound で要確認）。
  確認コマンド（ログインはしない）: `echo QUIT | openssl s_client -connect sv16724.xserver.jp:465 -verify_return_error 2>&1 | grep "Verify return code"`
- 旧 Gmail アドレスは、音楽側の切り替えが無効な間の音楽通知、学習・歌声の Devise のメール、学習・管理者向けのメールで引き続き使われます。歌声の登録画面のお問い合わせ先文言、プライバシーポリシー・特定商取引法の表記も旧アドレスのままです。
