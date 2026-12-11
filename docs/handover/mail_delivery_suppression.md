# 案内メールの宛先エラー自動停止（配送通知の専用受信箱）

繰り返し配信に失敗するアドレスへの案内メール（イベント案内・一斉配信・締め切りリマインド・エントリー依頼）を自動で止める仕組みです。

> ⚠️ 本番サーバーの操作・環境変数の変更・cron 登録・送信経路の切り替え・実メールの送信は、必ずユーザー確認後に行うこと。

## 0. 現在の状態（このコードをマージした直後）

- **本番の案内4種は現在 Gmail SMTP で送っている。** 配送通知はコード上 Gmail アカウント側に戻ると考えられ、専用箱には届かない（実際の戻り先は未検証）。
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

- 案内メールは Puma 内のジョブ（イベント案内・一斉配信・エントリー依頼）と cron の rails runner（締め切りリマインド）の両方から送られる。**有効化するときは両方の環境に同じ値を渡す**（Puma は再起動が必要）。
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

定期実行（**登録はユーザー確認後**）: 締め切りリマインドと同じ方法で環境変数を渡し、10分ごとに実行する。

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
| `accepted message_id=… sent_record=true` | 送信サーバーが受け付けた。`message_id` を控えてステップ3へ（この時点では届いた・戻ったは分からない） |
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

## 6. 送信経路の切替・切り戻し案（方法 B を採る場合・未実装）

NAKAMA の `BusinessMail::SenderConfig` と同じ形で、案内メール（`track_announcement_mail` を呼ぶメール）だけに適用する案。

| 設定名 | 内容 |
|---|---|
| `ANNOUNCEMENT_MAIL_SENDER_SCOPE` | 未設定: 従来どおり Gmail ／ `probe`: 確認メールだけ XServer ／ `announcements`: 案内4種＋確認メール |
| `ANNOUNCEMENT_SMTP_*` | XServer の SMTP（NAKAMA と同じアカウントでも可） |
| `ANNOUNCEMENT_MAIL_RETURN_PATH` | 専用箱のアドレス（エンベロープ送信者 = 通知の戻り先） |

- From は `BeMyStyle運営事務局 <be-my-style.jp のアドレス>`。Return-Path だけを専用箱にする。設定が欠けていれば従来の Gmail 経路で送る。
- 段階: `probe` で 5 の手順を確認 → `announcements` → 記録のみで照合結果を確認 → 送信抑止を有効化。
- 切り戻し: `ANNOUNCEMENT_MAIL_SENDER_SCOPE` を外して Puma を再起動（cron の締め切りリマインドは次の実行から戻る）。DB の変更は不要。
- 事前確認: XServer が認証ユーザーと異なる MAIL FROM（同じドメイン内）を受け付けるか、DKIM 署名が付くか。
- 送信元と同じ XServer 上の存在しないアドレスは、通知ではなく送信時のエラーで拒否される可能性がある（その場合は 5 のステップ2で分かる）。

## 7. 確認済みの範囲と未確認のこと

### ローカルで確認したこと（架空の通知・127.0.0.1 の検証用 IMAP サーバー）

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
- 本番の専用箱への IMAP 接続（ホスト名・証明書・認証方式）、cron 実行時の環境変数の渡り方、夜間停止明けの取り込み
- 実際に届く通知の Status の分布（記録のみの期間で確認し、対象コードを見直す）
