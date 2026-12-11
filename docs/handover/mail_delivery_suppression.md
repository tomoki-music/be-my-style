# 案内メールの宛先エラー自動停止（配送通知の専用受信箱）

繰り返し配信に失敗するアドレスへの案内メール（イベント案内・一斉配信・締め切りリマインド・エントリー依頼）を自動で止める仕組みです。

> ⚠️ 本番サーバーの操作・環境変数の変更・cron 登録・送信経路の切り替え・実メールの送信は、必ずユーザー確認後に行うこと。

## 0. 現在の状態（このコードをマージした直後）

- **本番の案内4種は現在 Gmail SMTP で送っている。** 配送通知はコード上 Gmail アカウント側に戻ると考えられ、専用箱には届かない（実際の戻り先は未検証）。
- 案内4種と確認メールだけを XServer 経由・MAIL FROM（配送通知の戻り先）=専用箱で送る切り替え（`ANNOUNCEMENT_MAIL_SENDER_SCOPE`）は実装済み。**既定は従来の Gmail 経路** で、設定しない限り何も変わらない（6 を参照）。
- **本番の専用箱への経路・IMAP の設定・cron は未設定。** 設定が無い間、取り込みは何もしない。
- **既定は「記録のみ」。** 送信抑止は `MAIL_DELIVERY_SUPPRESSION_ENFORCED=true` を明示的に設定したときだけ働く。
- **このコードだけで自動停止が稼働するわけではない。** 送信記録（`mail_deliveries`）は残り始めるが、通知を受け取る経路の開通・cron 登録・記録のみ期間の確認・有効化はすべて別工程。

## 1. 判定のしかた

数えるのは次の **すべて** を満たす配送通知だけです（`MailDeliverySuppressions::DsnIngestor` / `FailureClassifier`）。

1. 構造化された配送通知（RFC 3464 の `message/delivery-status` パート）がある。件名・本文の文言では判断しない
2. 通知に残っている元メールの Message-ID が、BeMyStyle が送った1通（`mail_deliveries`）と一致する
3. 通知の宛先（Final-Recipient / Original-Recipient）が、その1通の宛先と一致する
4. `Action: failed`（最終失敗）
5. `Status` が宛先側の理由と特定できるもの: **5.1.1・5.1.3・5.1.6・5.2.1・5.2.2**

数えないもの: `delayed` などの途中経過、4.x.x、5.1.7/5.1.8（送信者アドレス側）、5.4.4（経路）、5.7.x（ポリシー・認証）、その他の 5.x.x、Status なし（理由不明）。

- 同じ1通への通知は何通来ても1件（`(email_digest, mail_ref)` で一意）。
- 同じアドレスで **直近30日以内に別々の3通** が数えられたら「停止条件に達した」とする。
- 管理者が解除すると、解除時刻より前に送ったメールの失敗は以後数えない（過去の通知を取り込み直しても再停止しない）。
- メールアドレスそのものは保存しない（HMAC の `email_digest` だけ）。

## 2. 記録のみ／送信抑止

| 設定名 | 値 | 動き |
|---|---|---|
| `MAIL_DELIVERY_SUPPRESSION_ENFORCED` | 未設定・`true` 以外（既定） | **記録のみ**。停止条件に達した宛先は管理画面に出るが、案内メールは送り続ける |
| 同上 | `true`（厳密一致） | 停止中の宛先に案内メールを送らない |

- 案内メールは Puma 内のジョブ（イベント案内・一斉配信・エントリー依頼）と cron の rails runner（締め切りリマインド）の両方から送られる。**有効化するときは両方の環境に同じ値を渡す**（Puma は再起動が必要。置き場所と確認は 8-1・8-2）。
- 管理画面「メール配信停止」に、モード・受信箱の取り込み状況・照合できた最終失敗（最大30件）・停止条件に達した宛先が出る。
- 記録のみの間も、停止条件に達した宛先への送信時に `[MailDelivery] 記録のみ:` のログが出る（アドレスは出さない）。

## 3. 専用受信箱の取り込み（IMAP）

`MailDeliverySuppressions::ImapPoller` が専用受信箱を読み、1通ずつ `DsnIngestor` に渡します。

| 設定名 | 必須 | 内容 |
|---|---|---|
| `MAIL_SUPPRESSION_IMAP_HOST` | 必須 | IMAP サーバー（XServer のサーバーパネルで確認） |
| `MAIL_SUPPRESSION_IMAP_USER_NAME` | 必須 | 専用受信箱のアカウント |
| `MAIL_SUPPRESSION_IMAP_PASSWORD` | 必須 | 同パスワード（権限 600 の EnvironmentFile に置く） |
| `MAIL_SUPPRESSION_IMAP_PORT` | 任意 | 既定 993（TLS、証明書を検証する） |
| `MAIL_SUPPRESSION_IMAP_MAILBOX` | 任意 | 既定 `INBOX` |

- 必須の値が1つでも欠けていれば取り込まない（欠けたキー名だけをログに出す）。案内メールの送信には影響しない。
- 受信箱は読み取り専用（EXAMINE・`BODY.PEEK[]`）で開く。削除・既読化・移動はしない。
- 取り込み位置は `mail_delivery_inbox_cursors`（UIDVALIDITY と最後の UID）に1通ごとに記録する。
  通信切断・ジョブ再実行・EC2 夜間停止（02:00〜06:00 JST）の後も続きから読む。読み直しても件数は増えない。
- 同時実行は期限付きの印（10分）で防ぐ。EC2 停止で印が残っても期限後の実行が引き継ぐ。1回に読むのは最大200通。
- ログは件数・UID・例外のクラス名だけ（本文・アドレス・認証情報は出さない）。

定期実行（**登録はユーザー確認後**）: `config/cron/mail_delivery_suppression_poll.cron` の1行を ec2-user の crontab に足し、10分ごとに実行する（手順は 8）。

```cron
*/10 * * * * APP_ROOT=/home/ec2-user/be-my-style /home/ec2-user/be-my-style/bin/run_mail_delivery_suppression_poll >> /home/ec2-user/be-my-style/log/cron_mail_delivery_suppression_poll.log 2>&1
```

状態確認（読み取りのみ）: `bin/rails mail_delivery_suppressions:status`

## 4. 送信経路と通知の戻り先（コードと公開 DNS からの推定・未検証）

| 項目 | 2026-12-11 時点で分かっていること |
|---|---|
| 音楽側の案内4種の送信 | 共通の Gmail SMTP（`smtp.gmail.com:587`、credentials の Gmail アカウントで認証）。`config/environments/production.rb` で確認 |
| エンベロープ送信者（MAIL FROM） | Gmail SMTP では認証アカウントのアドレスになり、アプリから Return-Path を変えられないと考えられる（**未検証**） |
| 配送通知の戻り先 | 上記のとおりなら Gmail アカウントの受信箱。専用箱には届かない（**未検証**） |
| 通知の形式 | Gmail の通知が `message/delivery-status` と元メールの Message-ID を含むかは **未検証**（テストは架空の通知だけ） |
| 受信後に相手サーバーが返す通知 | 相手側の形式しだい。構造化されていなければ数えない（安全側） |
| XServer（be-my-style.jp） | 公開 DNS で MX は XServer、SPF に XServer を許可、DMARC は `p=none` |

専用箱まで届ける方法の候補（どちらも **今後の検証候補** で、実際の戻り先・照合可否は未検証）:

- **A. Gmail で転送**: Gmail アカウントで「差出人 mailer-daemon」のフィルタを作り、専用箱へ自動転送する。送信経路は変えない。
  Gmail の設定変更が必要で、通知が元の形のまま転送されるかは未確認。
- **B. 案内4種だけ送信経路を XServer に切り替え、エンベロープ送信者を専用箱にする**: Gmail アカウントに依存しない。
  From を be-my-style.jp のアドレスに変える必要がある。XServer が通知をどの形式でどこへ返すかは未確認。

## 5. 後日の検証手順（運営が管理するテスト用アドレスだけ）

確かめたいのは「通知がどの箱に戻るか」「元メールの Message-ID と宛先が通知に残り、照合できるか」の2点です。会員には送りません。
**送れたこと（ステップ2）と、通知を専用箱で受け取れたこと（ステップ3）は別々に確認・記録します。**

前提（すべてユーザー確認後）:

- 専用箱（例: `bounce@be-my-style.jp`）を作成し、本番に IMAP の設定を入れ、記録のみのまま cron で取り込みを動かしている。
- 方法 A または B で、通知が専用箱に届く経路を用意している。
- XServer で be-my-style.jp にキャッチオールが無いことを確認し、存在しないテスト用アドレス（例: `probe-nonexistent-20261220@be-my-style.jp`）を決める。
  確認メールの宛先は be-my-style.jp / be-my-style.com のアドレスだけに制限され、会員のアドレスは拒否される。

### ステップ1: 送信前の状態を控える

`bin/rails mail_delivery_suppressions:status` の `inbox_cursor` 行（`last_uid` など）を控える。

### ステップ2: 確認メールを1通送れたか

`bin/rails "mail_delivery_suppressions:send_probe[テスト用アドレス]"`

| 出力 | 記録すること |
|---|---|
| `accepted route=xserver message_id=… sent_record=true` | 送信サーバーが受け付けた。`route` と `message_id` を控えてステップ3へ（この時点では届いた・戻ったは分からない）。`route=gmail` なら専用経路ではないので検証にならない |
| `suppressed_before_send …`（終了コード失敗） | 送信抑止が有効で、テスト用アドレスが停止中。SMTP には渡していない。管理画面で解除してからやり直す |
| 専用経路の設定不足（キー名の一覧）で終了 | 送っていない。8-2 で不足キーを確かめる |
| `rejected_at_send error=…` | 送信時点で拒否され、配送通知は発生しない。**「IMAP 経由の照合は未確認」と記録して終了**。別の宛先（別サーバーにある運営管理のドメイン）を検討する |

### ステップ3: 最終通知を専用箱で受け取れたか

数分〜数十分後（cron の次の実行後）に確認する。

1. `mail_delivery_suppressions:status` で `last_uid` がステップ1より進み、`last_result` に件数が出ているか。
2. 管理画面「メール配信停止」の「照合できた最終失敗」に、種類「配送確認テスト」の行が出ているか。
   - 出ている → 2点（専用箱に戻る・照合できる）を確認できた。
   - 出ていない → 専用箱をメールソフトで確認し、通知が届いていれば .eml で保存して
     `bin/rails "mail_delivery_suppressions:inspect_dsn[保存した.eml,控えたmessage_id,テスト用アドレス]"` で原因を分ける。
     期待値は `structured_dsn=yes original_message_id=present message_id_match=true` / `action=failed status=5.1.1 counted=true recipient_match=true`。
   - 専用箱に通知が届いていない → Gmail アカウント側など別の箱に戻っていないか運営が確認し、「専用箱での受信は未確認」と記録する。

## 6. 案内メールの送信経路（専用箱に通知を戻す・方法 B）

`MailDeliverySuppressions::SenderRoute`。`track_announcement_mail` を呼ぶメール（案内4種と確認メール）だけに効く。
認証・パスワード再設定・NAKAMA・その他の通知・管理者向けメールは、この設定に関係なく従来の経路のまま。

| 設定名 | 必須 | 内容 |
|---|---|---|
| `ANNOUNCEMENT_MAIL_SENDER_SCOPE` | - | 未設定・その他の値: すべて Gmail（既定）／ `probe`: 確認メールだけ XServer ／ `announcements`: 案内4種＋確認メールを XServer |
| `ANNOUNCEMENT_SMTP_ADDRESS` | 必須 | XServer の SMTP サーバー（NAKAMA と同じサーバーでよい） |
| `ANNOUNCEMENT_SMTP_USER_NAME` | 必須 | SMTP 認証のアカウント（NAKAMA と同じアカウントでも可） |
| `ANNOUNCEMENT_SMTP_PASSWORD` | 必須 | 同パスワード |
| `ANNOUNCEMENT_MAIL_RETURN_PATH` | 必須 | 専用箱のアドレス（例 `bounce@be-my-style.jp`）。エンベロープ送信者 = 配送通知の戻り先。`@be-my-style.jp` 以外は受け付けない |
| `ANNOUNCEMENT_SMTP_PORT` | 任意 | 既定 465（接続開始時から TLS）。587 は STARTTLS 必須。証明書は検証する |
| `ANNOUNCEMENT_MAIL_FROM_ADDRESS` | 任意 | 既定 `info@be-my-style.jp`。表示名は「BeMyStyle運営事務局」。`@be-my-style.jp` 以外は受け付けない |

- From と送信サーバーは必ず同時に切り替える（Gmail 経由で From だけ変えると SPF/DMARC で失敗するため）。
- `announcements` で設定が欠けている・ドメイン違いの場合は、**案内を止めずに従来の Gmail 経路で送る**（キー名と理由だけを警告ログに出す）。
- 確認メール（`send_probe`）は、`probe`/`announcements` を指定しているのに設定が足りなければ **送信前に理由（キー名）を表示して送らない**
  （Gmail で送って検証結果を取り違えないため）。出力の `route=xserver|gmail` で、実際に使った経路を記録する。
- 配送通知の戻り先は SMTP の MAIL FROM（エンベロープ送信者）で渡す。Return-Path ヘッダーは最終の受信サーバーが付けるものなので、送るメールには入れない。
- 現在の段階と設定不足は、実行環境ごとに 8-2 の方法で確認する（値は出さず、キー名だけ）。
- 事前に確認が要ること（未検証）: XServer が認証ユーザーと異なる MAIL FROM（同じドメイン内）を受け付けるか・書き換えないか、DKIM 署名が付くか。
  送信元と同じ XServer 上の存在しないアドレスは、通知ではなく送信時のエラーで拒否される可能性がある（5 のステップ2で分かる）。

## 7. 確認済みの範囲と未確認のこと

### ローカルで確認したこと（架空の通知・127.0.0.1 の検証用 IMAP サーバー）

- 送信経路: 既定と `probe` では案内4種は Gmail 経路のまま。`announcements` では案内4種の From が be-my-style.jp、
  エンベロープ送信者が専用箱、SMTP 設定が XServer 側になる。
  認証・パスワード再設定・案内以外の通知・NAKAMA は切り替わらない。設定不足なら案内は Gmail で送り、確認メールは送信前に止まる。
- SMTP の実通信: 127.0.0.1 の検証用 SMTP サーバーに実際の Net::SMTP で送り、確認メール・案内の **MAIL FROM が専用箱、RCPT TO が宛先1件だけ**、
  本文に Return-Path ヘッダーが無いこと、RCPT TO で 550 を返されたら例外になり送信記録を残さないことを確認
  （`spec/services/mail_delivery_suppressions/smtp_envelope_spec.rb`。接続先だけを検証用サーバーに向け、TLS・認証は使っていない）。
- `send_probe`: 送信抑止中の宛先では SMTP に渡さず、`accepted` と表示せず失敗で終わる（`spec/tasks/mail_delivery_suppressions_rake_spec.rb`）。
- 送信 → 専用箱（検証用 IMAP）→ cron と同じ入口の PollInboxJob → 停止判定 → 次の送信を、設定値（ENV）の読み込みも含めて通した
  （`spec/services/mail_delivery_suppressions/return_path_end_to_end_spec.rb`）。

- 判定: 対象5コードだけを数える。遅延通知・送信者側・経路側・理由不明は0件。同じ1通の再取得は1件。別々の3通で停止条件に達する。
- 記録のみ（既定）: 3通の最終失敗で停止条件に達しても、案内4種（イベント案内・一斉配信・締め切りリマインド・エントリー依頼）は送られる。
- 送信抑止を有効にした場合: 停止中の宛先にだけ送らず、他の宛先には送る。解除後は過去の通知を取り込み直しても再停止しない。
- 取り込み: 実際の IMAP 通信（LOGIN・EXAMINE・UID SEARCH・UID FETCH）で、読み取り専用のまま取り込む。
  配送通知ではない・解析できないメールが混ざっても後続を取り込む。通信切断・DB エラーでは位置を進めず次回に再試行する。
  処理期限を過ぎて次の実行が引き継いだ後、古い実行は印・位置・結果を書き換えない。UIDVALIDITY の変更・再実行でも件数は増えない。
- ログに本文・アドレス・認証情報が出ないこと。未設定時に取り込みをせず、送信に影響しないこと。
- マイグレーションを使い捨てのローカル MySQL で適用・再実行できること。

### 本番で未確認のこと

- 本番の Gmail SMTP 経由の通知の実際の戻り先・形式（Message-ID と宛先が残るか）
- 方法 A・B での実際の戻り先と照合可否、XServer の MAIL FROM・DKIM の扱い
- XServer SMTP が送信を受け付けるか（`send_probe` の `accepted route=xserver`）と、通知が専用箱に戻り元メール・宛先に照合できるか（5 のステップ3）。この2つは別々に確認・記録する
- XServer の SMTP との TLS・認証（465/587）と、MAIL FROM を書き換えずに中継するか
- 本番の専用箱への IMAP 接続（ホスト名・証明書・認証方式）、夜間停止明けの取り込み
- 本番の Puma・cron が実際にどの設定を読んでいるか（8-1 の「本番で未確認」）
- 実際に届く通知の Status の分布（記録のみの期間で確認し、対象コードを見直す）

## 8. 本番への反映と切り戻し（すべてユーザー確認後・作業は利用者）

値の入力・Puma の再起動・crontab の変更は利用者が自分の端末で行う。会話・コマンド引数・ログに値を出さない。

### 8-1. 3つの実行環境が読む設定（リポジトリで確認できた範囲）

使う設定: `ANNOUNCEMENT_*`（6）・`MAIL_SUPPRESSION_IMAP_*`（3）・`MAIL_DELIVERY_SUPPRESSION_ENFORCED`（2）。どれもコードは送信・取り込みの時点で `ENV` を読む。

| 実行環境 | 何を送る・するか | 起動のされ方（根拠） | 設定の読み込み元 |
|---|---|---|---|
| Puma | イベント案内・一斉配信・エントリー依頼（ジョブは AsyncAdapter で Puma 内）・管理画面 | systemd の `puma` サービス（`docs/handover/deployment.md` の `systemctl restart puma`、`config/puma.rb`） | ① systemd が渡す環境変数（`Environment=`・`EnvironmentFile=`）② dotenv のファイル |
| 締め切りリマインド cron | 締め切りリマインド | ec2-user の crontab → `bin/run_event_deadline_reminders` → `rails runner`（`docs/handover/event_deadline_reminders.md`） | ① crontab の行で渡す変数（`APP_ROOT` だけ）と cron の既定の変数、スクリプトが付ける `RAILS_ENV`・`DISABLE_SPRING` ② dotenv のファイル |
| 受信 cron | 専用箱の取り込み | ec2-user の crontab → `bin/run_mail_delivery_suppression_poll` → `rails runner`（`config/cron/mail_delivery_suppression_poll.cron`） | 締め切りリマインド cron と同じ |

dotenv の動き（`Gemfile` の `dotenv-rails` は全環境で読み込み、版は `Gemfile.lock` の 2.8.1。gem のコードで確認）:

- Rails の起動時（`before_configuration`）に、アプリのディレクトリの `.env.production.local` → `.env.local` → `.env.production` → `.env` の順に読む。
- **すでにある環境変数は上書きしない**（`ENV[k] ||= v`）。**先に読んだファイルの値が勝つ**。
- 同名キーの優先順位は **起動時の環境変数（Puma なら systemd、cron なら crontab の行）＞ `.env.production.local` ＞ `.env.local` ＞ `.env.production` ＞ `.env`**。
- systemd の `KEY=`（空の値）も「すでにある」扱いになり、`.env` の値で埋まらない。このアプリは空を未設定として扱うため、Gmail 経路・記録のみ・取り込みなしになる。
- 読み込みは起動時に1回だけ。Puma（`preload_app!`）は再起動するまで古い値のまま。cron は毎回新しいプロセスなので、次の実行から新しい値になる。
- `/etc/be-my-style/puma.env`（root 600）は、運用資料（`business_web_push.md` など）では Puma の `EnvironmentFile` として扱われている。
  cron（ec2-user）はこのファイルを読まない（`business_media_attachments.md` の「`puma.env` は読まない」と同じ）。

このため、**3つの環境に同じ値を渡すには `~/be-my-style/.env` に置き、Puma 側（systemd）には同じキーを置かない** のが一番単純。
`puma.env` に置くと Puma だけに効き、cron の締め切りリマインド・取り込みには渡らない。

本番で未確認（リポジトリに無いため、利用者がサーバーで確かめる）:

- `puma` の systemd ユニットと drop-in の実際の内容（どのファイルを `EnvironmentFile` にしているか、`Environment=` に同名キーがあるか）
- `~/be-my-style` に `.env` 以外の dotenv ファイル（`.env.production.local`・`.env.local`・`.env.production`）があるか、そこに同名キーがあるか
- ec2-user の crontab の行に、同名キーを直接書いていないか

これらは値を表示せず、**キー名の件数だけ** で確かめる（例: `sudo grep -c -E '^(ANNOUNCEMENT_|MAIL_SUPPRESSION_IMAP_|MAIL_DELIVERY_SUPPRESSION_)' <ファイル>`。0 なら同名キーなし）。

### 8-2. 実行環境ごとの確認（モード・経路・必要な設定の有無だけ）

それぞれの実行環境が **自分で読めている状態** を見る。出力は段階・真偽・不足キー名だけで、値は出ない。

| 実行環境 | 見るところ | 必要な設定 |
|---|---|---|
| Puma | 管理画面「メール配信停止」の「記録のみ／送信抑止」と「案内メールの送信経路」（設定不足ならキー名） | モード・送信経路（IMAP は使わない） |
| 締め切りリマインド cron | `log/cron_event_deadline_reminders.log` に実行ごとに出る `mail_settings …` の行 | モード・送信経路（IMAP は使わない） |
| 受信 cron | `log/cron_mail_delivery_suppression_poll.log` に実行ごとに出る `mail_settings …` の行と `status=…` | IMAP（`inbox_configured=true`） |

```bash
# ec2-user で。最後の1行だけを見る
grep 'mail_settings' ~/be-my-style/log/cron_event_deadline_reminders.log | tail -n 1
grep 'mail_settings' ~/be-my-style/log/cron_mail_delivery_suppression_poll.log | tail -n 1
# 例: mail_settings mode=record_only sender_scope=probe sender_ready=true inbox_configured=true
```

- cron 側は、手で `bin/rails mail_delivery_suppressions:status` を実行するとログインシェルの環境変数が混ざり、cron と同じとは限らない。cron のログの行を正とする（手動の出力は参考）。
- 3か所のモード・段階が一致していることを確かめてから次の段階に進む。`.env` を変えたら Puma の再起動が要る（cron は次の実行から）。
- 締め切りリマインドは5分ごと、取り込みは10分ごとに `mail_settings` の行が1行増える（値は含まない）。

### 8-3. 段階の進め方

| 段階 | 変更 | 確認 |
|---|---|---|
| 0 | 専用箱を作成し、`MAIL_SUPPRESSION_IMAP_*` を `.env` に入れる。crontab を退避してから `config/cron/mail_delivery_suppression_poll.cron` の行を足す | 受信 cron のログに `inbox_configured=true` と `status=ok` が出る |
| 1 | `ANNOUNCEMENT_SMTP_*`・`ANNOUNCEMENT_MAIL_RETURN_PATH` を入れ、`ANNOUNCEMENT_MAIL_SENDER_SCOPE=probe` | 8-2 の3か所で `sender_scope=probe`・設定不足なし。5 の手順で確認メールを送り `accepted route=xserver` を記録 |
| 2 | 5 のステップ3で「専用箱に戻る」「照合できる」の両方を確認できたら `announcements` | 8-2 の3か所で `sender_scope=announcements`。管理画面の「照合できた最終失敗」を記録のみのまま見る |
| 3 | 記録のみの期間で誤判定が無いことを確かめてから `MAIL_DELIVERY_SUPPRESSION_ENFORCED=true` | 8-2 の3か所で `mode=enforce`（管理画面は「送信抑止: 有効」） |

### 8-4. 切り戻し

DB の変更は不要。送信記録・照合済みの失敗・停止の記録は残る。

| 戻したいもの | 操作 | 効く時点 |
|---|---|---|
| 送信抑止 | `.env` の `MAIL_DELIVERY_SUPPRESSION_ENFORCED` を消す（記録のみに戻る） | Puma は再起動後、cron は次の実行から |
| 送信経路 | `.env` の `ANNOUNCEMENT_MAIL_SENDER_SCOPE` を消す（全案内が Gmail に戻る。他の `ANNOUNCEMENT_*` は残してよい） | 同上 |
| 取り込み | crontab の該当行をコメントアウト（受信箱は読み取り専用で開くので、中身はそのまま残る） | 次の実行から |

- 戻したら 8-2 の3か所の表示を確認する。
- 特定の宛先だけ再開したいときは、管理画面で解除する（設定は変えない）。
