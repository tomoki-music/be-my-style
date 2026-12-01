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

- 受付は `Business::MediaUploadsController`（ログイン必須・NAKAMA の会員のみ）。Rails 標準の `/rails/active_storage/direct_uploads` はログイン不要なので使わない。
- 検証が済むまで、投稿者本人を含めて誰にも再生・取得させない（`Business::ChatAttachmentsController` が 404 を返す）。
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
- **拒否する理由**: 5分超・映像のない動画・映像を含む音声・対応外の形式・壊れたファイル・アップロード未完了。
- **費用**: S3 への読み込みは、1ファイルあたり数回の GET（合計で数KB〜数MB）。
- **実行のタイミング**: `Business::MediaVerificationJob` が投稿の保存後に実行する。本番は AsyncAdapter のため Puma の中で動く（軽い処理にしてある）。再起動などで実行されなかった検証は、片づけの処理がやり直す。
- **初期実装に含めないもの**: EC2 上での動画の圧縮・形式の変換・サムネイルの作成。

## 5. 本番で必要な設定（利用者の作業）

### 5-1. S3 の CORS（必須。ブラウザから S3 へ直接 PUT するため）

バケット `be-my-style-bucket` の「アクセス許可 → CORS」に、次の設定を**追加**する（既存のルールがあれば残す）。

```json
[
  {
    "AllowedOrigins": ["https://be-my-style.com", "https://www.be-my-style.com"],
    "AllowedMethods": ["PUT"],
    "AllowedHeaders": ["Content-Type", "Content-MD5", "Content-Disposition"],
    "ExposeHeaders": [],
    "MaxAgeSeconds": 3600
  }
]
```

- 再生（`<video src>`）は通常の読み込みなので、GET の CORS は不要。
- 確認方法: 本番の NAKAMA で動画を選び、「アップロード済み」になること。CORS が未設定の場合は「アップロードできませんでした」と出る（受付の記録は 24時間後に片づけで消える）。

### 5-2. S3 バケットが非公開であることの確認（推奨）

- 「パブリックアクセスをすべてブロック」が ON になっていること。バケットポリシーで公開読み取り（`Principal: "*"` の `s3:GetObject`）をしていないこと。
- アプリは署名付き URL だけを使うので、非公開のままで動く。

### 5-3. IAM

アプリの既存の IAM ユーザーが、このバケットに対して `s3:PutObject` / `s3:GetObject` / `s3:DeleteObject` を持っていれば、追加は不要（既存の添付で使っている権限）。

### 5-4. 片づけの cron（必須）

1時間ごとに実行する。

```cron
15 * * * * APP_ROOT=/home/ec2-user/be-my-style /home/ec2-user/be-my-style/bin/run_business_media_cleanup >> /home/ec2-user/be-my-style/log/cron_business_media_cleanup.log 2>&1
```

- 書き方は、既存の締め切りリマインドの cron（`bin/run_event_deadline_reminders`）に合わせている。パスは本番の実際の配置に合わせて確認する。
- 処理の内容
  - 投稿に使われないまま 24時間を過ぎたアップロードを削除する
  - 検証が終わっていない添付の検証をやり直す
  - 拒否してから 30日を過ぎた添付を外す
- 状況の確認: `rails business_media:status`（件数と合計容量だけ。ファイル名・会員は出さない）
- cron が止まっていても、同じ人が次にアップロードするときに、その人の 24時間を過ぎた未送信分は削除する。

### 5-5. デプロイ

- マイグレーション `20261204100000_create_business_media_uploads`（新しい表1つ。既存の表は変更しない）
- CSS・JS の変更あり（`assets:precompile` が必要）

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
