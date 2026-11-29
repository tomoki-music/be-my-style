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
- プライベートのプロジェクト・スレッド投稿の通知は、送信時点で内部を閲覧できる人にだけ名前を出し、それ以外は「新しい通知があります」にする。
- 未読数: 通知ベルと同じ件数を送り、Service Worker がアイコンに付ける。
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

VAPID の鍵（公開鍵・秘密鍵）は NAKAMA 専用に新しく作り、Puma の `/etc/be-my-style/puma.env` に入れます。値は会話・コマンド履歴・ログに出さないでください。
この PR をデプロイした後（web-push gem が入った後）に行います。

```bash
# 本番サーバー上（ec2-user）
cd ~/be-my-style

# 1. 鍵を作って、そのまま puma.env へ入れる（画面に値を出さない）
umask 077
tmp=$(mktemp)
RAILS_ENV=production bundle exec ruby -rweb_push -e 'k = WebPush.generate_key; puts k.public_key; puts k.private_key' > "$tmp"
sed -n 1p "$tmp" | sudo bms-set-secret BUSINESS_WEB_PUSH_VAPID_PUBLIC_KEY
sed -n 2p "$tmp" | sudo bms-set-secret BUSINESS_WEB_PUSH_VAPID_PRIVATE_KEY --restart
shred -u "$tmp" 2>/dev/null || rm -f "$tmp"

# 2. 入ったかを件数だけで確認する（2 なら OK。値は出さない）
sudo grep -c '^BUSINESS_WEB_PUSH_VAPID_[A-Z_]*=.\+' /etc/be-my-style/puma.env
```

- `bms-set-secret` がパイプからの入力やこのキー名を受け付けない場合は、手順 1 の ruby の行の `> "$tmp"` を外して実行し、表示された 2 行を `sudo bms-set-secret <キー名>` の入力欄にそれぞれ貼り付けてください（貼り付け後は端末の表示を消す）。
- 再起動後、`ssh bms-check status` で `puma_active=active`・`puma_error_lines_60m=0` を確認する。
- 鍵を作り直すと、それまでの購読はすべて使えなくなる（Push サービスが 401/403 を返す）。各端末で通知設定から「この端末で通知を受け取る」を押し直してもらう必要があるため、作り直さない。
- 切り戻し: 2 つのキーを puma.env から消して Puma を再起動する。送信も購読も止まり、通知設定は「開いている間の未読数」だけに戻る（購読のデータは残る）。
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
