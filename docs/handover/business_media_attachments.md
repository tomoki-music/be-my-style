# NAKAMA の動画・音声の添付

スレッド・コミュニティの会話・個別メッセージで、動画・音声を添付できる。既存の添付ボタン（クリップのアイコン）から選ぶ。音楽側は対象外。

> ⚠️ 本番の S3 設定・cron の登録・EC2 での作業は、**必ず利用者の確認のうえで利用者が行う**（Claude Code は本番の設定値・秘密情報を扱わない）。

## 1. 仕組み

```
ブラウザ ──(1) 受付: ファイル名・容量・チェックサムだけ ──▶ Rails  POST /business/media_uploads
         ◀─────────── 署名付きのアップロード先(容量・MD5・Content-Type を固定) ──
ブラウザ ──(2) ファイル本体を PUT ───────────────────────▶ S3（EC2 を通らない）
ブラウザ ──(3) 投稿: 本文 + signed_id ────────────────────▶ Rails（添付として紐づける）
Rails(Puma内のジョブ) ──(4) 検証: 先頭・目次の範囲だけ GET ─▶ S3
閲覧者 ──(5) 再生ボタン ─▶ Rails(閲覧権限の確認) ─▶ 1時間有効の署名付き URL へ転送 ─▶ S3
```

- 受付は `Business::MediaUploadsController`（ログイン必須）。入力欄が添付先（コミュニティの会話・スレッド・個別メッセージ）を渡し、**その添付先へ投稿できる人にだけ**署名付き URL を発行する（`Business::MediaUploads::Target`。投稿の送信と同じ判定）。Rails 標準の `/rails/active_storage/direct_uploads` はログイン不要なので使わない。
- 投稿の確定時も、各コントローラーが従来どおり投稿権限を確かめたうえで、**本人がその添付先に向けてアップロードした、未使用・未拒否のもの**だけを添付にする（モデルでも投稿者本人・同じ宛先かを確かめる）。
- 添付・取り消し・片づけの削除は、先に1件ずつ「確保」（`claimed_at` の条件付き UPDATE）してから行う。同じファイルを2つの投稿に付けたり、添付の途中で削除したりしない。送信に失敗したときに削除するのは、その送信で確保したものだけ。
- 検証が済むまで、投稿者本人を含めて誰にも再生・取得させない（`Business::ChatAttachmentsController` が 404 を返す）。
- Active Storage 標準の配信 URL（`/rails/active_storage/blobs/...`・`representations/...`）では、動画・音声を検証の前後とも配信しない（`BusinessMediaBlobGuard`）。本人は受付の応答で signed_id を受け取るため、標準の窓口が使えると検証前のファイルを取得できてしまうため。
- 検証で拒否したファイルは、S3 の本体を削除する。投稿の添付の記録は残し、投稿者本人にだけ理由を表示する（30日後に片づけで外す）。
- Rails 標準の自動解析（`VideoAnalyzer`）は、ファイル全体を EC2 にダウンロードして ffprobe を実行する。そのため NAKAMA の動画・音声では行わない（受付時に `analyzed: true` を付ける）。

## 2. 制限

| 項目 | 値 | 定義 |
|---|---|---|
| 動画 | MP4・MOV（M4V）、**5分以内**（端末の丸めのため +0.5秒まで許容）、**100MB まで** | `BusinessMediaUpload::VIDEO_*` |
| 音声 | M4A・MP3・WAV、**20MB まで**（長さの制限なし） | `BusinessMediaUpload::AUDIO_MAX_SIZE` |
| 画像・資料 | 従来どおり 1ファイル10MB | `BusinessChatContent::MAX_ATTACHMENT_SIZE` |
| 1投稿の件数 | 画像・資料・動画・音声を合わせて **最大5件** | `BusinessChatContent::MAX_ATTACHMENTS` |
| 1投稿の合計容量 | **200MB まで** | `BusinessMediaUpload::POST_TOTAL_MAX_SIZE` |
| 1人あたり | 未送信のアップロードは10件まで、24時間で30件・1GB まで | `BusinessMediaUpload::PENDING_MAX_COUNT` / `DAILY_MAX_*` |

制限は画面に常時は出さず、合わないファイルを選んだときだけ理由を出す。

### 100MB の妥当性

- iPhone の標準設定（HEVC・1080p/30fps）の動画は、およそ 1分あたり 60MB 前後なので、5分では 300MB 前後になる。4K ではさらに大きい。**100MB では、5分の動画は撮影時の画質のままでは入らない**ことが多い。
- そのまま入る目安は次のとおり。
  - iPhone（HEVC・1080p）でおよそ 1分半
  - H.264（互換性優先）でおよそ 1分
  - 写真アプリ・LINE などで書き出した 720p 程度の動画なら、5分でも 50〜100MB
- EC2 は通さないため、上限を上げても EC2 の負担は増えない。上限を上げた場合の影響は、S3 の保存容量と再生時の転送量（費用）、ブラウザからのアップロード時間。
- 初期値は 100MB のままにしている。利用状況を見て、例えば 300MB（`VIDEO_MAX_SIZE` と `POST_TOTAL_MAX_SIZE` の見直し）を検討する。

## 3. 対応形式と端末

| 端末 | 撮影・保存される形式 | 添付 | 再生 |
|---|---|---|---|
| iPhone（カメラ・高効率） | MOV / HEVC(H.265) | ○ | iPhone・Mac の Safari：○。Chrome（Windows・Mac・Android）：端末が HEVC のハードウェア再生に対応していれば○。Firefox：環境による。再生できない場合は「ファイルを開く」で端末の別アプリで開く |
| iPhone（カメラ・互換性優先） | MOV / H.264 | ○ | ほぼすべて○ |
| Android（標準カメラ） | MP4 / H.264（機種・設定により HEVC） | ○ | H.264 はほぼすべて○ |
| PC（書き出した動画） | MP4 / H.264 | ○ | ○ |
| WebM（PC の画面録画など） | — | ×（初期実装の対象外） | — |
| iPhone ボイスメモ | M4A（AAC） | ○ | ○（「ロスレス」で録音した ALAC は Chrome などで再生できないことがある） |
| Android の録音アプリ | M4A（AAC）が多い | ○ | ○ |
| MP3・WAV | — | ○ | ○ |
| OGG・Opus・AMR・3GP | — | × | — |

- iPhone の Safari でファイルを選ぶと、iOS がアップロード前に形式を変換（H.264 化・圧縮）することがある。どちらの形式でも受け付ける。
- 実機では未確認（「6. 未確認」を参照）。

## 4. 検証の方法（サーバー側）

`Business::MediaUploads::Inspector` が、拡張子やブラウザの申告ではなく、ファイルの中身を読んで判定する。S3 から**必要な範囲だけ**を読み、ファイル全体は EC2 に持ってこない。

- **MP4・MOV・M4A**（ISO BMFF / QuickTime）
  - 先頭から各ボックスの見出し（16バイト）を順にたどり、目次（`moov`）だけを読む。`moov` がファイルの最後にある iPhone の撮影直後の形にも対応する。
  - `mvhd` から長さ（`duration / timescale`）を読み、各トラックの `hdlr` で映像（`vide`）・音声（`soun`）の有無を確かめる。
  - `moov` の大きさが 16MB を超えるもの、ボックスの大きさが矛盾するもの、`moov` が見つからないもの（撮影・書き出しの途中）は拒否する。
- **MP3**: 先頭の MPEG 音声フレームの同期ビット（Layer III）を確かめる。ID3 タグがある場合は、タグの後ろにフレームが続くことを確かめる。
- **WAV**: `RIFF` / `WAVE` / `fmt ` チャンクがあることを確かめる。
- **拒否する理由**: 5分超・映像のない動画・映像を含む音声・対応外の形式・壊れたファイル・アップロード未完了・確認の上限超え。
- **案内**: 動画を長さ・容量のどちらで断るときも「動画は5分以内かつ100MB以内のものを添付できます」と両方の条件を出し、容量のときは「短く切るか、画質を下げて書き出してから選んでください」と添える。
- **上限**: 1ファイルの確認につき、読み取りの総量 約16MB（目次の上限 + 64KB）、S3 へのリクエスト 72回、時間 20秒。超えたら拒否する（`Inspector::MAX_READ_BYTES` / `MAX_REQUESTS` / `TIME_LIMIT`）。時間はリクエストの前ごとに確かめ、1回のリクエスト自体は S3 クライアントの読み取りタイムアウトで止まる。
- **やり直しの上限**: S3 につながらないなどで結果が出ない場合は pending のまま片づけの処理がやり直すが、試みた回数が5回（`BusinessMediaUpload::MAX_VERIFICATION_ATTEMPTS`）に達したら拒否する。
- **費用**: S3 への読み込みは、1ファイルあたり数回の GET（合計で数KB〜数MB）。
- **実行のタイミング**: `Business::MediaVerificationJob` が投稿の保存後に実行する。本番は AsyncAdapter のため Puma の中で動く（軽い処理にしてある）。再起動などで実行されなかった検証は、片づけの処理がやり直す。
- **初期実装に含めないもの**: EC2 上での動画の圧縮・形式の変換・サムネイルの作成。

## 5. 本番で必要な設定（管理者の作業）

> 以下は管理者が自分の端末・本番サーバーで実行する。Claude Code は実行しない。どの手順も**設定値・秘密情報を画面に出さない**（確認は件数・真偽だけを出す）。
> AWS CLI は管理者の権限を持つプロファイルで実行する（例では `--profile <管理者のプロファイル>`）。

### 5-1. S3 バケットが非公開であることの確認（デプロイ前）

読み取りだけで、設定は変えない。

```bash
B=be-my-style-bucket; P=<管理者のプロファイル>

# (1) パブリックアクセスのブロック: 4つとも true であること
aws s3api get-public-access-block --bucket "$B" --profile "$P" \
  --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text

# (2) バケットポリシーで公開になっていないこと: False であること（ポリシーが無い場合は NoSuchBucketPolicy のエラー = 公開ポリシーなし）
aws s3api get-bucket-policy-status --bucket "$B" --profile "$P" --query 'PolicyStatus.IsPublic' --output text

# (3) ACL で全員・認証済み全員に権限を渡していないこと: 0 であること
aws s3api get-bucket-acl --bucket "$B" --profile "$P" \
  --query "length(Grants[?contains(Grantee.URI || '', 'global/AllUsers') || contains(Grantee.URI || '', 'global/AuthenticatedUsers')])" --output text

# (4) オブジェクトの所有者: BucketOwnerEnforced であること（ACL 無効）。違う場合は記録だけして、変更は別途判断する
aws s3api get-bucket-ownership-controls --bucket "$B" --profile "$P" --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text

# (5) 署名なしで一覧を取れないこと: 403 であること
curl -s -o /dev/null -w '%{http_code}\n' "https://$B.s3.ap-northeast-1.amazonaws.com/"
```

- コンソールで見る場合: S3 → `be-my-style-bucket` → 「アクセス許可」タブで、「パブリックアクセスをブロック」が「オン」、「バケットポリシー」に `"Principal": "*"` の `s3:GetObject` が無い、「オブジェクト所有者」が「ACL 無効」。
- どれかが期待と違う場合は、**動画・音声の公開前に**対処を決める（アプリは署名付き URL だけを使うので、非公開にしても動く）。

### 5-2. S3 の CORS（必須。デプロイ前）

ブラウザから S3 へ直接 PUT するため、既存の CORS ルールを残したまま、次の1件だけを追加する。

追加するルール（`/tmp` などではなく、自分だけが読める作業ディレクトリに置く）:

```bash
umask 077; mkdir -p ~/bms-cors && cd ~/bms-cors
cat > add_rule.json <<'JSON'
{
  "ID": "nakama-media-direct-upload",
  "AllowedOrigins": ["https://be-my-style.com", "https://www.be-my-style.com"],
  "AllowedMethods": ["PUT"],
  "AllowedHeaders": ["Content-Type", "Content-MD5", "Content-Disposition"],
  "ExposeHeaders": [],
  "MaxAgeSeconds": 3600
}
JSON
```

手順（中身は画面に出さず、件数だけを出す）:

```bash
B=be-my-style-bucket; P=<管理者のプロファイル>

# (1) 現在の設定を退避する。CORS が未設定なら空として扱う
if aws s3api get-bucket-cors --bucket "$B" --profile "$P" > cors_before.json 2> cors_err.txt; then
  echo "既存ルール: $(jq '.CORSRules | length' cors_before.json) 件"
elif grep -q NoSuchCORSConfiguration cors_err.txt; then
  echo '{"CORSRules":[]}' > cors_before.json; echo "既存ルール: 0 件（未設定）"
else
  echo "取得に失敗（権限などを確認）"; false
fi

# (2) 同じ ID のルールがあれば置き換え、無ければ追加する（他のルールはそのまま）
jq --slurpfile add add_rule.json \
  '.CORSRules = ([.CORSRules[] | select(.ID != "nakama-media-direct-upload")] + $add)' cors_before.json > cors_after.json
echo "適用後のルール: $(jq '.CORSRules | length' cors_after.json) 件"

# (3) 適用する
aws s3api put-bucket-cors --bucket "$B" --profile "$P" --cors-configuration file://cors_after.json

# (4) 確認: 追加したルールが1件あり、それ以外のルールの件数が変わっていないこと
aws s3api get-bucket-cors --bucket "$B" --profile "$P" > cors_check.json
echo "追加ルール: $(jq '[.CORSRules[] | select(.ID == "nakama-media-direct-upload")] | length' cors_check.json) 件"
echo "その他のルール: 前 $(jq '[.CORSRules[] | select(.ID != "nakama-media-direct-upload")] | length' cors_before.json) 件 → 後 $(jq '[.CORSRules[] | select(.ID != "nakama-media-direct-upload")] | length' cors_check.json) 件"
```

- 元に戻すとき: `aws s3api put-bucket-cors --bucket "$B" --profile "$P" --cors-configuration file://cors_before.json`（元が未設定だった場合は `aws s3api delete-bucket-cors --bucket "$B" --profile "$P"`）。
- コンソールで行う場合: 「アクセス許可」→「Cross-Origin Resource Sharing (CORS)」→「編集」で、既存の配列の最後に上の `add_rule.json` の `{ … }` を1つ追加して保存する（既存の要素は消さない）。
- 再生（`<video src>`）は通常の読み込みなので、GET の CORS は不要。
- 確認は「7. 未確認」の実機確認で行う（CORS が未設定・誤りの場合は、選んだ動画が「アップロードできませんでした」になる。受付の記録は 24時間後に片づけで消える）。

### 5-3. IAM

アプリの既存の IAM ユーザーが、このバケットに対して `s3:PutObject` / `s3:GetObject` / `s3:DeleteObject` を持っていれば、追加は不要（既存の添付で使っている権限）。

### 5-4. 片づけの cron（必須。デプロイ後）

`bin/run_business_media_cleanup` を1時間ごとに実行する。

| 項目 | 内容 |
|---|---|
| 実行ユーザー | `ec2-user`（既存の締め切りリマインドの cron と同じ。アプリのディレクトリの所有者） |
| 環境変数 | crontab の行で `APP_ROOT` だけを渡す。DB は `~/be-my-style/.env`（dotenv）、S3 は Rails の credentials から読むため、cron の最小限の環境で動く（締め切りリマインドと同じ）。`puma.env` は読まない。秘密値を crontab に書かない |
| ログ | `~/be-my-style/log/cron_business_media_cleanup.log`（件数だけを出す。ファイル名・会員・設定値は出さない）。既存の `/etc/logrotate.d/be-my-style-cron` の対象に入っているか確認する |
| 重複実行防止 | スクリプトが `flock -n`（`$APP_ROOT/tmp/business_media_cleanup.lock`）を取る。前回が終わっていなければ `skipped reason=previous_run_in_progress` と出して終わる。flock が無いサーバーでは `failed reason=flock_not_found` で止まる |

登録（本番サーバー上、`ec2-user` で）:

```bash
# (1) 退避
crontab -l > ~/crontab_backup_$(date +%Y%m%d%H%M%S).txt 2>/dev/null || true

# (2) 先に手動で1回実行し、finish exit_status=0 と件数が出ることを確かめる
APP_ROOT=/home/ec2-user/be-my-style /home/ec2-user/be-my-style/bin/run_business_media_cleanup

# (3) 既存の行を残したまま1行追加する（同じ行が既にあれば追加しない）
LINE='15 * * * * APP_ROOT=/home/ec2-user/be-my-style /home/ec2-user/be-my-style/bin/run_business_media_cleanup >> /home/ec2-user/be-my-style/log/cron_business_media_cleanup.log 2>&1'
( crontab -l 2>/dev/null | grep -vF 'bin/run_business_media_cleanup'; echo "$LINE" ) | crontab -

# (4) 確認: 該当の行が1行・他の行の数が変わっていないこと
crontab -l | grep -c 'bin/run_business_media_cleanup'
crontab -l | grep -vc 'bin/run_business_media_cleanup'
```

- 毎時15分（締め切りリマインドの5分ごとの実行と重ならない時刻に寄せている）。EC2 は JST 02:00〜06:00 に自動停止するので、その間は実行されない（問題なし。次の実行でまとめて片づける）。
- 処理の内容
  - 投稿に使われないまま 24時間を過ぎたアップロードを削除する（添付の途中で確保されているもの・添付になったものは削除しない）
  - 検証が終わっていない添付の検証をやり直す（5回で打ち切り）
  - 拒否してから 30日を過ぎた添付を外す
- 状況の確認: `RAILS_ENV=production bundle exec rails business_media:status`（件数と合計容量だけ。ファイル名・会員は出さない）
- 翌朝の確認: `tail -n 20 ~/be-my-style/log/cron_business_media_cleanup.log` で `finish exit_status=0` が並んでいること
- cron が止まっていても、同じ人が次にアップロードするときに、その人の 24時間を過ぎた未送信分は削除する。

### 5-5. デプロイ

- マイグレーション `20261204100000_create_business_media_uploads`（新しい表1つ。既存の表は変更しない）
- CSS・JS の変更あり（`assets:precompile` が必要。デプロイの処理に含まれる）

### 5-6. 順序

1. 5-1 非公開の確認 → 5-2 CORS の追加（デプロイ前に済ませても、既存の機能には影響しない）
2. PR のマージ → 自動デプロイ（JST 02:00〜06:00 は避ける）→ デプロイ成功・稼働コミット・マイグレーション up を確認
3. 5-4 cron の登録（手動で1回実行してから）
4. 実機確認（「7. 未確認」の項目）

## 6. 費用の考え方

- **保存**: S3 標準（東京）で 1GB あたり月 0.025 USD 前後。100MB の動画を 100本保存して、月 0.25 USD 前後。
- **転送**: 再生のたびに S3 からインターネットへの転送量が発生し、1GB あたり 0.114 USD 前後（月 10TB まで）。100MB の動画を 50回再生すると 5GB で 0.6 USD 前後。**保存より再生の転送量が費用の中心になる。**
- 抑える工夫
  - 再生ボタンを押すまで読み込まない（`preload="none"`・自動再生なし）
  - 未送信・拒否したファイルを片づける
  - 1人あたりのアップロード量を制限する
- 再生が増えたら、CloudFront（S3 からの転送より単価が安く、キャッシュも効く）や、軽い形式への変換（別サーバー・MediaConvert など）を検討する。
- 料金は AWS の最新の料金表で確認すること（上の数字は目安）。

## 7. 未確認

- iPhone（Safari・ホーム画面のアイコン）・Android（Chrome）・PC での実機の撮影 → アップロード → 再生
- iPhone で HEVC の動画を選んだときに、iOS が変換するかどうか
- 本番の S3 の CORS 設定後のアップロード（設定前は失敗する）
- 本番の S3 のパブリックアクセスのブロックの状態（以前から未確認。`docs/handover` の Business 本番反映前チェックを参照）
- 長時間・大容量（100MB 近く）のアップロードにかかる時間と、モバイル回線での中断・再試行
