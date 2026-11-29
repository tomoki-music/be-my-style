# NAKAMA の Web Push とホーム画面アイコンのバッジ

NAKAMA をホーム画面に追加した端末へ、閉じている間も新しい通知を届け、アイコンに未読の印・数を付ける仕組みです。
VAPID の鍵を本番に入れるまでは Web Push は動きません（通知設定は「開いている間の未読数」だけになります）。

## 構成

| 部分 | 場所 | 役割 |
|------|------|------|
| Web アプリの設定 | `GET /business/manifest.webmanifest`（`Business::AppManifestsController`） | ホーム画面に追加したとき NAKAMA のアプリとして開く（scope `/business`） |
| Service Worker | `GET /business/sw.js`（`Business::ServiceWorkersController`、`app/views/business/service_workers/show.js.erb`） | Push を受けて通知を表示し、`setAppBadge` で未読数を付ける。通知をタップすると通知一覧を開く。画面の取得（fetch）は扱わない |
| 端末の購読 | `business_push_subscriptions`（`BusinessPushSubscription`）、`POST/DELETE /business/push_subscription` | 端末（endpoint）ごとに1人の会員。送信先は Apple・Google・Mozilla・Microsoft の Push サービスだけ受け付ける |
| 送信 | `Notification` の after_create_commit → `Business::WebPushDeliveryJob` → `Business::WebPush::Deliver` | 購読している人への NAKAMA の通知だけ。送信時点で、既読・画面内の通知オフ・退会・閲覧権限を確かめ直す |
| 画面 | 通知設定「この端末への通知（ホーム画面アイコン）」（`business/push_subscription.js`）、全画面の `business/app_badge.js` | 購読の登録・解除、開いている間のバッジの同期 |

### 送る・送らないの判断（送信時）

- 送る通知: 通知ベルに出る NAKAMA の通知（`Notification.for_business`）。画面内の通知をオフにしている間の通知（`hidden_in_app`）は送らない。
- 中身: 通知一覧と同じ文面（例「〇〇さんがフォローしました」）。投稿・メッセージの本文は載せない。タップ先は通知一覧。
- プライベートのプロジェクト・スレッド投稿の通知は、送信時点で内部を閲覧できない人には送らない（通知一覧と同じ条件。`Business::NotificationVisibility`）。
- 未読数（`Business::UnreadNotificationCount`）: 通知ベルの未読から、いま閲覧できないプロジェクトの通知を除いた数。画面の表示・未読数 API・Push で同じ。通知ベルの件数は従来どおりなので、閲覧できない通知がある間はベルの方が多くなる。
- Push サービスが 404/410 を返した購読は削除する。それ以外の失敗（401/403 など）は購読を残してログに出す（endpoint はログに出さない）。

### 既読化・ログアウト・アカウント切替

- 既読化: 通知一覧を開くと 0 件になり、その画面でバッジを消し、表示中の NAKAMA の通知も閉じる。iPhone は「表示しない Push」を送れないため、**別の端末のバッジは、その端末で NAKAMA を開くか、次の通知が届くまで残る**。
- ログアウト: この端末の購読を外す（`config/initializers/business_web_push.rb`。署名付き cookie で端末を識別）。ほかの端末の購読は残る。
- アカウント切替: 前の人の購読はログアウト時に外れ、新しい人が通知設定でオンにするまで誰にも届かない。同じ端末で別の人がオンにすると、その人に付け替える。
- 退会: 購読を削除する。

## 端末ごとの表示

| | アプリを開いている間 | アプリを閉じている間 |
|---|---|---|
| iPhone・iPad（iOS 16.4 以降、ホーム画面のアイコンから開き、通知設定でオン） | アイコンに未読数（画面を開く・戻るたびに更新）。画面内のベルも同じ数 | 新しい通知がロック画面・通知センターに出て、アイコンに未読数 |
| iPhone の Safari のタブ | 画面内のベルだけ（Web Push・バッジは使えない） | なし |
| Android の Chrome（ホーム画面に追加・インストールして、通知設定でオン） | 画面内のベル。アイコンの数字は非対応 | 新しい通知が通知欄に出て、アイコンに丸印（通知を消すか、通知一覧を開くと消える） |
| PC の Chrome・Edge（インストールして、通知設定でオン） | アイコンに未読数 | 通知が出て、アイコンに未読数 |

## 本番の設定（利用者が行う）

VAPID の鍵（公開鍵・秘密鍵の組）は、専用のスクリプト `script/ops/bms-check/bms-set-web-push-vapid` がサーバー上で作り、`/etc/be-my-style/puma.env` に登録します。
既存の `bms-set-secret` は使いません。設定名がスクリプト内で固定されていて Web Push の 2 つを受け付けず、値を 2 回読むためパイプで渡せず、既存の値を上書きするためです。

スクリプトの動き:
- 1 つの鍵から公開鍵・秘密鍵を取り出し、秘密鍵から公開鍵を計算し直して一致を確かめてから書く（組が食い違わない）。
- どちらかの設定名が既にあれば、何も変えずに終了コード 3 で止まる（上書きしない）。
- 2 つの設定を 1 回の書き込みで追加し、読み直して確かめてから Puma を再起動する（`--no-restart` で再起動しない）。
- 値は画面・引数・履歴・ログに出さない（表示は「あり(87文字)」のような文字数だけ）。1 つ前の内容は `puma.env.prev`（600）に残す（`bms-set-secret` と同じ）。
- 検証: `spec/script/bms_set_web_push_vapid_spec.rb` が、ダミーの設定ファイルに対して本物のスクリプトを実行する。追加・既存の行の保持・権限・両方を書いた後に 1 回だけ再起動すること・既存の鍵があれば止まること・片方だけでも止まること・値を表示しないこと・作った鍵でアプリが VAPID の署名と暗号化をできることを確かめている（CI の全件テストでは Ubuntu 上でも実行される）。

この PR をマージ・デプロイした後に、本番サーバー上（ec2-user）で行います。

```bash
# 0. レビュー済みの SHA-256（PR #268 に書いた値）と、照合してから実行する関数
EXPECTED=33b1cfafaf81607891267e2fdd073763b3321e50f4fca3ffb1de01b84a3df9b7
BIN=/usr/local/sbin/bms-set-web-push-vapid
vapid() { if echo "$EXPECTED  $BIN" | sudo sha256sum -c --status -; then sudo "$BIN" "$@"; else echo "SHA-256 が一致しないため実行しません"; return 1; fi; }

# 1. root 所有の場所へコピーし、コピーした方を照合する（一致しなければ消す）
sudo install -m 755 -o root -g root ~/be-my-style/script/ops/bms-check/bms-set-web-push-vapid "$BIN"
echo "$EXPECTED  $BIN" | sudo sha256sum -c - || sudo rm -f "$BIN"    # 「OK」と出ること

# 2. 検証用ファイルで試す（本番設定・Puma には触れない）
vapid --selftest   # 「登録しました（…あり(87文字) / …あり(43文字)）」
vapid --selftest   # 「既に登録があるため変更していません」（上書きしないこと）
sudo sed -i '/^BUSINESS_WEB_PUSH_VAPID_/d' /etc/be-my-style/selftest.env   # 試した鍵を消す

# 3. 本番に登録する
vapid --status     # 「…=なし / …=なし」であること
vapid              # 登録 → Puma を再起動 →「Puma: active」
vapid --status     # 「…=あり(87文字) / …=あり(43文字)」
```

- 手元の Mac から `ssh bms-check status` で `puma_active=active`・`puma_error_lines_60m=0` を確認する。
- 反映の確認: PC の Chrome で NAKAMA にログインし、通知設定に「この端末で通知を受け取る」が出ること（鍵が無いと「未読数の表示を許可する」になる）。
- 失敗したとき: 終了コード 3 は登録済み（変更なし）、4 は鍵の生成を確かめられなかった（変更なし）、5 は書き込み後の確認に失敗（`puma.env.prev` に 1 つ前の内容）。いずれも Puma は再起動しない。
- 鍵を作り直すと、それまでの購読はすべて使えなくなる（Push サービスが 401/403 を返す）。各端末で通知設定から「この端末で通知を受け取る」を押し直してもらう必要があるため、作り直さない（スクリプトも作り直しはしない）。
- 切り戻し: 2 つの設定の行を消して Puma を再起動する。送信も購読も止まり、通知設定は「開いている間の未読数」だけに戻る（購読のデータは残り、同じ鍵を戻せば再開できる）。
- 送信先: EC2 から `*.push.apple.com`・`fcm.googleapis.com` などへの HTTPS（443）の外向き通信が必要（通常は許可済み）。

## 実機での確認

### iPhone（iOS 16.4 以降）

1. Safari で `https://be-my-style.com/business` を開く → 共有 →「ホーム画面に追加」（iOS 26 は「Webアプリとして開く」をオンのまま）。
2. ホーム画面の NAKAMA のアイコンから開き、ログインする（Safari とはログイン状態が別）。
3. プロフィール → 通知設定 →「この端末で通知を受け取る」→ 通知を「許可」。「現在：オン」になる。
4. NAKAMA を閉じ（ホーム画面に戻る）、別のアカウントからフォロー・個別メッセージなどを送る。
5. 通知が届き、アイコンに数字が付くこと。通知をタップすると通知一覧が開き、数字が消えること。
6. 許可を「許可しない」にしてしまった場合: 設定 → 通知 → NAKAMA →「通知を許可」。

### Android（Chrome）

1. Chrome で `https://be-my-style.com/business` を開く → メニュー →「ホーム画面に追加」または「アプリをインストール」。
2. 追加したアイコンから開き、通知設定 →「この端末で通知を受け取る」→ 通知を「許可」。
3. アプリを閉じ、別のアカウントから通知を送る → 通知欄に届き、アイコンに丸印が付くこと（ランチャーの「通知ドット」がオンの場合）。
4. 許可しなかった場合: 設定 → アプリ → Chrome（またはインストールした NAKAMA）→ 通知 → 許可。

### ログ

```bash
ssh bms-check status   # puma_error_lines_60m
```

Rails のログ（`production.log`）では `[Business::WebPush]` で、無効な購読の削除・送信失敗（ステータスのみ）が分かる。
