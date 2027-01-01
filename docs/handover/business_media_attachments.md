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
- サーバーが受け付ける上限は 100MB のまま。100MB を超える動画は、選んだ人の端末の中で圧縮してから添付できる（次の 2-1）。

### 2-1. 端末での圧縮（100MB を超える動画）

元の動画は **1000MB 以内・5分以内**（1MB = 1,048,576 バイト＝1MiB。上限は 1,048,576,000 バイトちょうどまでで、1バイトでも超えれば断る。1MB = 100万バイトで表示する iPhone・Mac では約1,049MB（1.05GB）にあたる）。100MB 以下の動画は従来どおりそのままアップロードする（圧縮しない）。

| 項目 | 内容 |
|---|---|
| 始め方 | 選ぶと「画質を下げて送信」が出る。押したときだけ圧縮を始め、終わるとそのままアップロードする。投稿は「送信」を押したとき |
| 出力 | MP4（H.264 + AAC）。縦横比を保って長辺 1280px 以内（拡大しない）・最大 30fps・映像は最大 5Mbps。向きは、縮小を書き出しに任せたときは元と同じ回転の印で、1コマずつ縮小したときは画素に焼き込んで保つ |
| 容量 | 90MB を目標にビットレートを決める。書き出しが指定のビットレートを大きく超える場合に備え、途中の実績から仕上がりを見積もり、100MB に収まらない見込みなら早めに止めて、ビットレート（3回目以降は長辺も 960px・640px）を下げてやり直す（やり直しは最大3回）。100MB を超えたものはアップロードしない |
| 音声 | AAC はそのまま写す（作り直さない）。AAC 以外は AAC に作り直す。残せないときは失敗にする。元から無い動画は無いまま |
| 縮小の方法 | **①を優先し、だめなら②に1回だけ切り替えて初めからやり直す。** ① 縮小を端末の H.264 の書き出しに任せる（`business/video_encoder_scaler.js`）。canvas・GPU の描画を通らないため iPhone で速い。② 1コマずつ縮小する（`business/video_frame_resizer.js`）。標準の処理（2D canvas）と WebGL を見比べ、色・向きが一致し、かつ WebGL のほうが速いときだけ WebGL を使う。30fps に落とすときに捨てるコマは縮小しない |
| ①を使う条件 | 縮小が必要で、SDR で、画素が正方形の動画。始めの1秒分を試しに圧縮し、大きさ・向き・色を元の動画と見比べてから本番の圧縮を始める。できあがりも3か所で見比べる。HDR は色の変換が要るため、初めから②を使う |
| ②に切り替える理由 | 非対応（unsupported）・向きや色や大きさが合わない（mismatch）・失敗（failed）・20秒進まない（stalled）・メモリ不足（memory）。画面に理由を出す。取り消し・容量超過・音声を残せない・画面が隠れて止まったときは切り替えない |
| 使えるかの判定 | OS・ブラウザの名前やバージョンでは決めない。選んだ時点で H.264 の書き出し、始めた時点でその動画の復号・音声を実際に確かめる |
| 失敗したとき | 理由と、短く切る・手動で画質を下げる案内を出す。端末の中の失敗はサーバーに記録が残らないため、文末に `（記号: 理由-進み具合%）`、②に切り替えた後の失敗では `（記号: 理由-進み具合%-①をやめた理由）` を添える（問い合わせのときに伝えてもらう）。**サーバー側での変換には切り替えない** |
| 段階と時間の表示 | 圧縮の準備 → 圧縮 → 圧縮した動画の確認 → アップロードの準備 → アップロード → （送信後）サーバーでの確認、を分けて出す。圧縮・アップロードは進み具合を % で出す。終わると「アップロード済み（圧縮 ○分○秒・アップロード ○秒）」と、まだ投稿していないことを出す。遅いという問い合わせでは、この表示を聞けばどちらに時間がかかったかが分かる |
| 残り時間 | 圧縮を始めて10秒後から、それまでの速さで見積もって出す。20分を超える見込みのときは、短く切る・手動で画質を下げる案内を添える（自動では止めない） |
| メモリ | 元の動画は必要な部分だけを読む（読み込みの一時置き場は最大 8MB）。復号したフレームも数枚ずつしか持たない。やり直し・再試行は、前の復号・書き出しを手放してから始める（待つのは最大5秒）。圧縮は同時に1本だけ |
| 後始末 | 元の動画は S3 にもサーバーにも送らない。出力は 4MB ごとに Blob にして書きため（全体をまとめて写さない）、完了・取り消し・失敗のどれでも手放す。取り消し・停止の検出（60秒進まない）は、端末の処理の返事を待たずに終える。別の画面へ移ると止まる |
| 引き継がない情報 | 撮影場所などの付随情報 |
| 定義 | `BusinessMediaUpload::VIDEO_SOURCE_MAX_SIZE`・`VIDEO_COMPRESS_TARGET_SIZE`、`app/assets/javascripts/business/video_compressor.js` |

**容量の判定の場所**

| 判定 | 上限 | 場所 |
|---|---|---|
| 圧縮できる元の動画 | 1000MB（1,048,576,000 バイト） | ブラウザだけ（`chat_media_upload.js`。値は `VIDEO_SOURCE_MAX_SIZE` から渡す）。元の動画はサーバーに届かないため、サーバーでは判定しない |
| 保存する動画 | 100MB | ブラウザ（圧縮の途中・結果）と、サーバーの受付・検証の両方 |
| 1投稿の合計 | 200MB・5件 | ブラウザ（圧縮する動画は 100MB として数える）とサーバーの両方 |

どれも 1MB = 1,048,576 バイトで数える。

サーバー側の確認（容量・長さ・形式・投稿の権限）は変えていない。圧縮した動画も、ほかの動画と同じ受付と検証を通る。

**本文の保護**: スレッドは既存の下書きで本文・返信先が残る（圧縮中に画面が読み込み直されたときは、動画が添付されていないことも伝える）。下書きの無いお知らせ・個別メッセージは、圧縮とそのアップロードの間だけ本文をそのタブの `sessionStorage` に置き、画面が読み込み直されたら1回だけ戻す。会員ごとに分け、圧縮の終了・送信・ログアウト・別の会員での表示で消す（最長1時間）。

**ライブラリ**: Mediabunny 1.66.8（MPL-2.0）。`public/vendor/mediabunny/1.66.8/` に、npm の配布物 `dist/bundles/mediabunny.min.cjs` へ入手先のコメントを1行足しただけのものと、ライセンスの全文を置いている（元のファイルの SHA-256: `444d8b97aae51b9c702b3eba5506ac45b2aee96bc41d9e76525e7fb957bcb65d`）。圧縮を選んだときだけ読み込む（約770KB、gzip なら約200KB）。

- MPL-2.0 は、圧縮した JavaScript の配信を実行形式の配布として扱い、ソースコードの入手方法を伝えることを求めている（[Mozilla の FAQ](https://www.mozilla.org/en-US/MPL/2.0/FAQ/) Q16・Q17）。先頭のコメントで伝えている。ライブラリ自体を書き換えた場合は、変えたファイルのソースも公開が必要になるため、書き換えない。アプリ側のコードの公開は求められない。
- H.264・AAC の変換はブラウザ・OS に内蔵の機能を使い、コーデックは同梱していない。

**対応の目安**（2026年12月に [caniuse](https://caniuse.com/webcodecs)・[WebKit](https://webkit.org/blog/17333/webkit-features-in-safari-26-0/) で確認。実際の可否は上の判定で決まる）

| 環境 | 映像の変換 | 音声 |
|---|---|---|
| iPhone Safari 26 以降 | ○ | AAC はそのまま写す。AAC 以外も作り直せる |
| iPhone Safari 16.4〜18.7 | ○（API はある） | AAC はそのまま写す。AAC 以外の音声は圧縮できない（AudioEncoder が無い） |
| iPhone Safari 16.3 以前 | × | × |
| Android Chrome | 端末の H.264 の書き出しによる | AAC はそのまま写す |
| Android Firefox | × | × |
| PC の Chrome・Safari 26 以降 | ○ | ○ |

### 2-2. 実機での確認（本番反映の前）

`script/video_compression_device_check.py` を Mac で動かすと、同じ Wi-Fi の iPhone・Android から、本番と同じ圧縮の処理を試せる。Rails・DB・S3 は使わず、選んだ動画は端末の外へ送らない。

```bash
python3 script/video_compression_device_check.py
```

ログインや秘密情報の入力はない（求められたら、このページではないので閉じる）。ページは GET で受け取るだけで、通信・フォーム送信は CSP でも禁止している。

1. Mac に、開く URL（`https://<Mac の IP>:8443/`）と、今回の起動だけの証明書の SHA-256 フィンガープリントが出る
2. 端末で URL を開くと、公的な認証局の証明書ではないため警告が出る。**すぐに進まず**、警告の詳細から証明書を表示し、SHA-256 が Mac の表示と全桁同じことを確かめる（起動のたびに変わる）
   - 同じ → 今回起動した Mac のテストサーバーなので、進んでよい
   - 違う・表示できず確かめられない → 進まずに閉じる
3. 100MB を超え 1000MB 以内・5分以内の動画を選んで「圧縮する」を押し、できた動画をその場で再生する。結果の文字を控える。もう一度押して、途中で「取り消す」も試す。取り消したときも、元の動画の解像度・コーデックと、最後まで続けた場合の時間の見込みが出る（長くかかる端末では、最後まで待たずに 1〜2分で判断できる）
4. 終わったら端末のページを閉じ、Mac で Ctrl+C（証明書も消える）

まず iPhone で確認する。Android は、確認するまで「未確認」のままにする。

確認する動画: 縦・横の撮影、HDR、4K・60fps、スローモーション、音声なし、5分近い動画。見る点: 向き・縦横比・色（白っぽくならないか）・最後まで音がずれないか・かかった時間・発熱・途中で画面を消した／別のアプリへ移ったとき。

### 2-3. 容量と、解像度・コーデックの負荷（PC での計測）

2026-12-31、Mac（M4・16GB）で計測。素材はどれも合成した 4分55秒・30fps・縦向き・AAC 音声付き。出力はすべて 84.6〜85.7MB の H.264。**iPhone・Android の結果ではない。** 1MB = 1,048,576 バイト。

圧縮の処理（`BusinessVideoCompressor`）を直接呼んで計測しており、添付の受付の判定は通っていない。1003MB の素材は 1,052,189,116 バイト（約1003.4MB）で上限を超えるため、**実際の画面では断られる**（圧縮の負荷を見るための参考値）。

| 元の動画 | Chrome 159 | Playwright の WebKit | メモリの増え方の最大（Chrome / WebKit、ブラウザ全体） |
|---|---|---|---|
| 4K・HEVC・1003MB（上限超え・参考） | 26秒 | 90秒 | 約470MB / 約260MB |
| 4K・HEVC・266MB | 27秒 | 94秒 | 約360MB / 約230MB |
| 1080p・HEVC・974MB | 26秒 | 37秒 | 約350MB / 計測に別のプロセスが混ざったため除外 |
| 1080p・H.264・971MB | 26秒 | 37秒 | 約350MB / 約290MB |

- 時間は容量ではほとんど変わらず、WebKit では解像度で約2.5倍変わる。メモリも、元の容量に比例しては増えない（出力の約85MB は含まれる）
- 同時に開いていたフレームは最大18枚、復号・書き出しはそれぞれ1つで、終わった後の残りは 0
- 1回の読み込みは最大 4.8MB（WebKit）

### 2-4. 段階ごとの時間（2027年1月の速度改善）

「iPhone で5分弱の動画の処理が5分以上かかる」という報告を受けて、段階を分けて計測した。**Mac（M4）の Playwright WebKit での計測で、iPhone の実測ではない。** 素材は合成した4分31秒・縦向き・HEVC・AAC 音声付き。

| 段階 | 時間 | 備考 |
|---|---|---|
| 解析 | 0.1秒未満 | 長さ・解像度・fps は目次から読む |
| 圧縮 | 下の表 | 全体のほとんど。うち8〜9割が「縮小した結果をコマとして取り出す」処理 |
| できた動画の確認・チェックサム | 1秒未満 | |
| S3 へのアップロード | 未計測（回線による） | 圧縮後は最大100MB。90MB なら上り 10Mbps で約75秒、30Mbps で約25秒（計算値） |
| 投稿後の検証 | 本番は未計測 | 投稿の直後にジョブが動き、毎時の片付けは待たない。S3 へのリクエストは6〜7回・約16〜300KB |

| 元の動画（4分31秒） | 変更前 | 変更後（②） |
|---|---|---|
| 1080p・60fps・747MB | 66.0秒 | 17.9秒 |
| 4K・30fps・977MB | 84.6秒 | 27.4秒 |

- 画質（SSIM の差 0.002 以内）・容量・コマ数・長さは変更前と同じで、音声データは完全に一致する。解像度・ビットレートの設定は変えていない
- 長辺 960px に下げても、変更後の時間はほとんど縮まらない（画質を下げる「速さ優先」の設定は設けない）
- HDR（10bit HLG）は WebGL が遅いため、標準の処理のまま。60fps では捨てるコマを縮小しない分だけ速くなり（1080p で 68→33秒、4K で 159→84秒）、30fps では変わらない（Mac の WebKit、271秒に換算した値）
- iPhone の写真から選ぶと、ページに渡る前に iOS が形式を変換することがある（3 を参照）。その時間はページからは測れない

**本番での検証の待ち時間を見る**（管理者が実行。読み取りだけ。ファイル名・会員は出さない）

```bash
cd ~/be-my-style && RAILS_ENV=production bundle exec rails runner '
BusinessMediaUpload.verified.order(id: :desc).limit(10).each do |u|
  posted = ActiveStorage::Attachment.where(blob_id: u.blob_id).minimum(:created_at) or next
  puts "#{u.kind} #{(u.byte_size / 1048576.0).round(1)}MB 受付から投稿まで#{(posted - u.created_at).round}秒 投稿から確認済みまで#{(u.verified_at - posted).round}秒 試行#{u.verification_attempts}回"
end'
```

「受付から投稿まで」は、アップロードと、本文を書いて「送信」を押すまでの時間の合計。「投稿から確認済みまで」が数秒なら、検証は待ち時間の原因ではない。

### 2-5. iPhone の実機での比較（2027-01-01）

iPhone 17・iOS 27.2.1・Chrome。素材は H.264・SDR・1080×1920・30fps・約271秒・761.3MB・AAC 音声付きの1本だけ。

| 方式 | 最後までの圧縮 | |
|---|---|---|
| #317 まで（2D canvas） | 135.4秒 | |
| 1コマずつ縮小（WebGL の自動切り替え。上の②） | 46.4秒 | 切り替え先として採用 |
| WebGPU で縮小 | 46.6秒 | ②と同じ速さのため、採用しない |
| **縮小を書き出しに任せる（上の①）** | **15.9秒** | 採用。出力 46.4MB・720×1280・30fps |

- ①の音声データは元と完全に一致し、映像と音声のずれの変化は 0ms。見た目の確認では、音ズレなし・色は元とほぼ同じ・熱さは普通
- 実測は比較用のページで行った。**採用した処理には始めの試し圧縮と見比べが加わっており、その分を含む iPhone での時間は未計測**（Mac の WebKit・約271秒の素材では合わせて約0.7秒）。2-2 の確認ページで測れる
- 1本だけの結果で、HEVC・HDR・60fps・4K・回転の印が付いた動画や、ほかの機種・Android で同じ速さになるとは限らない。HEVC・60fps・4K・回転の印（90/180/270度）・HDR・正方形でない画素は、Mac の WebKit と Chrome で、向き・大きさ・音声が正しいことだけを確かめた
- アップロードと、投稿後の検証にかかる本番の時間は未計測
- iPhone のこの動画では、写真から選んでも iOS の事前変換は起きなかった（元が H.264・SDR）

**音声データが1つ減っていた件**: iPhone の AAC は先頭に再生されない準備用の区間（2112サンプル、約44ms）があり、ライブラリが写すときに1パケット（約21ms）を切っていた。同じ形の素材で再現し、復号した波形は元と完全に同じだった。今は `video_compressor.js` の `keepPriming` で、この区間も含めて写す。0.15秒を超える区間は、撮影後に切り取った部分の音声かもしれないため残さない。

**写真から選んだときの iOS の事前変換**（WebKit のソース `WKFileUploadPanel.mm`（公開版のブランチ 7622〜7626.1.17）で確認。実機では未確認）

- NAKAMA の入力欄では、Safari は写真に「互換形式」を要求する。HEVC・HDR の動画は H.264・SDR に変換されると見込まれる（Mac の Apple 純正の変換では、4K・30fps・HDR・4分31秒が H.264・SDR になり、2分14秒かかった）
- `accept` に `image/*` を足しても避けられない。通常の設定では「互換形式」のままで、仮に元の形式で受け取る設定でも、Safari 自身が H.264 へ変換する
- 写真の選択画面は、変換が終わるまで閉じない。ページには、終わってから動画が渡る
- 変換した動画の中（`mvhd`）には、変換を始めた時刻が入る。これと受け取った時刻の差で、変換の時間が分かる（Mac の変換で確認: 実際 17.2秒に対し約17秒）。iCloud からのダウンロードの時間は含まない
- 避けられる可能性があるのは「ファイル」アプリから選ぶ、選択画面の「オプション」で「現在」の形式を選ぶ、の2つ。どちらも実機で確かめる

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

- iPhone の Safari で写真から動画を選ぶと、iOS がページに渡す前に形式を変換することがある。どちらの形式でも受け付ける。
  - [WebKit の実装](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/ios/forms/WKFileUploadPanel.mm)（`_preferredAssetRepresentationMode`）では、`accept` に `image/*` がない入力欄は「互換形式」を要求する。NAKAMA の入力欄はこれにあたる。HEVC の動画は H.264 になると容量が増えるため、**撮影時は 1000MB 以内でも、受け取った時点で 1000MB を超えて断られることがある**（実機では未確認。ページからは元の容量は分からない）
  - 断るときは実際に受け取った容量と、「ファイル」アプリから選ぶ方法を案内する
  - `accept` に `image/*` を足すと写真が HEIC のまま渡され、添付できない形式になるおそれがあるため、変更しない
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
- **画面の更新**: 「確認しています」は、検証が済むと画面を開き直さなくても再生欄（または拒否の理由）に変わる（`business/media_status.js` が `chat_attachments/:id/media_status` に間隔を空けて問い合わせる。閲覧権限の判定は配信と同じ。検証前は 204 を返すだけで、再生できるようにはしない）。
- **実行のタイミング**: `Business::MediaVerificationJob` が投稿の保存後に実行する。本番は AsyncAdapter のため Puma の中で動く（軽い処理にしてある）。再起動などで実行されなかった検証は、片づけの処理がやり直す。
- **含めないもの**: EC2 上での動画の圧縮・形式の変換・サムネイルの作成。

## 5. 本番で必要な設定（管理者の作業）

> 以下は管理者が実行する。Claude Code は実行しない。どのブロックも**判定（OK/NG・件数）だけを表示し、設定値・秘密情報・アカウントIDは出さない**。

**実行場所**: 管理者の Mac のターミナル（zsh・bash どちらでも可）。AWS CLI v2 と `jq` が必要（`brew install awscli jq`）。本番 EC2 やアプリの IAM ユーザーでは行わない。

**必要な権限**（管理者のプロファイル。対象は `be-my-style-bucket` だけでよい）

| 手順 | 権限 |
|---|---|
| 5-1 非公開の確認（読み取りのみ） | `s3:GetBucketPublicAccessBlock` / `s3:GetBucketPolicyStatus` / `s3:GetBucketAcl` / `s3:GetBucketOwnershipControls` |
| 5-2 CORS の追加 | `s3:GetBucketCORS` / `s3:PutBucketCORS`（元が未設定で戻す場合のみ、削除も `s3:PutBucketCORS` で行える） |

**0. プロファイルの設定と本人確認**（最初に1回。以降のブロックは同じターミナルで実行する）

1行目の `ここを実際のプロファイル名に置き換える` を、**管理者の実際の AWS CLI プロファイル名**（`aws configure list-profiles` で表示される名前）に書き換えてから貼り付ける。書き換え忘れ・ログインできない場合は `P` を空にして止まり、以降のブロックも実行されない。

```bash
P=ここを実際のプロファイル名に置き換える
case "$P" in ""|*ここを*|*"<"*) echo "P を実際のプロファイル名に置き換えてから、このブロックを貼り直してください"; P= ;;
*) r=$(aws sts get-caller-identity --profile "$P" --query Arn --output text 2>/dev/null); if [ -n "$r" ]; then echo "実行者: $(echo "$r" | sed -E 's/:[0-9]{12}:/:<アカウントID>:/')"; else echo "このプロファイルでログインできません（名前・ログイン状態を確認）"; P=; fi ;; esac
```

### 5-1. S3 バケットが非公開であることの確認（ブロック A・デプロイ前・読み取りのみ）

```bash
if [ -z "$P" ]; then echo "先に 0 で P を設定してください"; else
B=be-my-style-bucket
r1=$(aws s3api get-public-access-block --bucket "$B" --profile "$P" --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text 2>/dev/null | tr -s ' \t' ' ')
r2=$(aws s3api get-bucket-policy-status --bucket "$B" --profile "$P" --query 'PolicyStatus.IsPublic' --output text 2>&1)
case "$r2" in False) r2=OK ;; *NoSuchBucketPolicy*) r2="OK(ポリシーなし)" ;; True) r2="NG(公開ポリシーあり)" ;; *) r2="取得失敗" ;; esac
r3=$(aws s3api get-bucket-acl --bucket "$B" --profile "$P" --query "length(Grants[?contains(Grantee.URI || '', 'global/AllUsers') || contains(Grantee.URI || '', 'global/AuthenticatedUsers')])" --output text 2>/dev/null)
r4=$(aws s3api get-bucket-ownership-controls --bucket "$B" --profile "$P" --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text 2>/dev/null)
r5=$(curl -s -o /dev/null -w '%{http_code}' "https://$B.s3.ap-northeast-1.amazonaws.com/")
echo "1 パブリックアクセスのブロック: $([ "$r1" = "True True True True" ] && echo OK || echo "NG/取得失敗")"
echo "2 バケットポリシー: $r2"
echo "3 ACLの全員向け権限: $([ "$r3" = "0" ] && echo "OK(0件)" || echo "NG/取得失敗")"
echo "4 オブジェクト所有者: $([ "$r4" = "BucketOwnerEnforced" ] && echo "OK(ACL無効)" || echo "要確認(ACL有効または取得失敗)")"
echo "5 署名なしの一覧取得: $([ "$r5" = "403" ] && echo "OK(403)" || echo "NG(HTTP $r5)")"
fi
```

- 5つとも OK なら次へ。NG・要確認があれば、**動画・音声の公開前に**対処を決める（アプリは署名付き URL だけを使うので、非公開にしても動く）。4 が「要確認」でも、1〜3・5 が OK なら公開状態ではない。

### 5-2. S3 の CORS（ブロック B-1・B-2・デプロイ前）

ブラウザから S3 へ直接 PUT するため、既存の CORS ルールを残したまま、ID `nakama-media-direct-upload` のルールを1件だけ追加する（同じ ID が既にあれば置き換える）。作業ファイルは `~/bms-cors/`（本人だけが読める権限）に置き、中身は画面に出さない。

**B-1. 準備（まだ設定は変えない）**: 現在の設定を退避し、追加後の設定を作って件数を表示する。最初の状態は `cors_original.json` に一度だけ保存する。

```bash
if [ -z "$P" ]; then echo "先に 0 で P を設定してください"; else
B=be-my-style-bucket
umask 077; mkdir -p ~/bms-cors && cd ~/bms-cors
cat > add_rule.json <<'JSON'
{"ID":"nakama-media-direct-upload","AllowedOrigins":["https://be-my-style.com","https://www.be-my-style.com"],"AllowedMethods":["PUT"],"AllowedHeaders":["Content-Type","Content-MD5","Content-Disposition"],"ExposeHeaders":[],"MaxAgeSeconds":3600}
JSON
if aws s3api get-bucket-cors --bucket "$B" --profile "$P" > cors_before.json 2> cors_err.txt; then :
elif grep -q NoSuchCORSConfiguration cors_err.txt; then echo '{"CORSRules":[]}' > cors_before.json
else echo "CORSの取得に失敗（権限を確認）"; rm -f cors_before.json; fi
if [ -s cors_before.json ]; then
  [ -e cors_original.json ] || cp cors_before.json cors_original.json   # 最初の状態は一度だけ保存（戻すとき用）
  jq --slurpfile add add_rule.json '.CORSRules = ([.CORSRules[] | select(.ID != "nakama-media-direct-upload")] + $add)' cors_before.json > cors_after.json
  echo "既存ルール: $(jq '.CORSRules | length' cors_before.json) 件（うち同じIDの旧ルール: $(jq '[.CORSRules[] | select(.ID == "nakama-media-direct-upload")] | length' cors_before.json) 件）"
  echo "適用後: $(jq '.CORSRules | length' cors_after.json) 件 → 問題なければ B-2 へ"
fi
fi
```

「適用後」が「既存ルール − 同じIDの旧ルール + 1」になっていれば B-2 へ。

**B-2. 適用と確認**

適用コマンドの成否にかかわらず、設定を**再取得して JSON で比較**する（空の配列・null を除き、並びをそろえて比べる。S3 は空の `ExposeHeaders` を返さないことがあるため）。

- 追加ルールが `add_rule.json` と一致し、その他のルールが適用前（`cors_before.json`）と一致 → 「完了（OK）」
- 全体が適用前と同じ → 「設定は適用前のまま」（変更されていないことを再取得で確認できた場合だけ、こう表示する）
- それ以外 → 「想定外の状態」。戻しは行わずに連絡する
- 再取得できない → 「判定不能」で止まる。再実行も戻しもせずに連絡する

```bash
if [ -z "$P" ]; then echo "先に 0 で P を設定してください"; elif [ ! -s ~/bms-cors/cors_after.json ]; then echo "先に B-1 を実行してください"; else
B=be-my-style-bucket; cd ~/bms-cors
if aws s3api put-bucket-cors --bucket "$B" --profile "$P" --cors-configuration file://cors_after.json 2>/dev/null; then echo "適用コマンド: 成功"; else echo "適用コマンド: 失敗（結果は再取得で確認します）"; fi
st=ok
if aws s3api get-bucket-cors --bucket "$B" --profile "$P" > cors_check.json 2> cors_check_err.txt; then :
elif grep -q NoSuchCORSConfiguration cors_check_err.txt; then echo '{"CORSRules":[]}' > cors_check.json
else st=unknown; fi
if [ "$st" = unknown ]; then
  echo "判定不能: 適用後の設定を再取得できませんでした。ここで止めて、再実行も戻しもせずに連絡してください"
else
  # 比較用の正規化: 空の配列・null の項目を除き、キーと配列の並びをそろえる(S3 は空の ExposeHeaders を返さないことがあるため)
  N='def norm: with_entries(select(.value != [] and .value != null)) | with_entries(if (.value|type) == "array" then .value |= sort else . end);'
  added=$(jq -n --slurpfile c cors_check.json --slurpfile a add_rule.json "$N"' ([$c[0].CORSRules[] | select(.ID == "nakama-media-direct-upload") | norm]) == [($a[0] | norm)]')
  others=$(jq -n --slurpfile c cors_check.json --slurpfile b cors_before.json "$N"' ([$c[0].CORSRules[] | select(.ID != "nakama-media-direct-upload") | norm]) == ([$b[0].CORSRules[] | select(.ID != "nakama-media-direct-upload") | norm])')
  same=$(jq -n --slurpfile c cors_check.json --slurpfile b cors_before.json "$N"' ([$c[0].CORSRules[] | norm]) == ([$b[0].CORSRules[] | norm])')
  echo "追加ルールの内容: $([ "$added" = true ] && echo "一致（1件）" || echo "不一致")"
  echo "その他のルール: $([ "$others" = true ] && echo "適用前と同じ" || echo "適用前と異なる")"
  if [ "$added" = true ] && [ "$others" = true ]; then echo "結果: 完了（OK）"
  elif [ "$same" = true ]; then echo "結果: 設定は適用前のまま（再取得で確認）。原因を確認してから B-2 をやり直してください"
  else echo "結果: 想定外の状態。戻しは行わずに連絡してください"; fi
fi
fi
```

**戻すとき**（最初の状態 `cors_original.json` に戻し、再取得して比較する）

```bash
if [ -z "$P" ]; then echo "先に 0 で P を設定してください"; elif [ ! -s ~/bms-cors/cors_original.json ]; then echo "最初の状態の退避（cors_original.json）がありません。戻さずに連絡してください"; else
B=be-my-style-bucket; cd ~/bms-cors
if [ "$(jq '.CORSRules | length' cors_original.json)" = "0" ]; then
  aws s3api delete-bucket-cors --bucket "$B" --profile "$P" 2>/dev/null && echo "戻しコマンド: 成功（元は未設定）" || echo "戻しコマンド: 失敗（結果は再取得で確認します）"
else
  aws s3api put-bucket-cors --bucket "$B" --profile "$P" --cors-configuration file://cors_original.json 2>/dev/null && echo "戻しコマンド: 成功" || echo "戻しコマンド: 失敗（結果は再取得で確認します）"
fi
st=ok
if aws s3api get-bucket-cors --bucket "$B" --profile "$P" > cors_rollback_check.json 2> cors_rollback_err.txt; then :
elif grep -q NoSuchCORSConfiguration cors_rollback_err.txt; then echo '{"CORSRules":[]}' > cors_rollback_check.json
else st=unknown; fi
if [ "$st" = unknown ]; then echo "判定不能: 再取得できませんでした。ここで止めて連絡してください"; else
  N='def norm: with_entries(select(.value != [] and .value != null)) | with_entries(if (.value|type) == "array" then .value |= sort else . end);'
  back=$(jq -n --slurpfile c cors_rollback_check.json --slurpfile o cors_original.json "$N"' ([$c[0].CORSRules[] | norm]) == ([$o[0].CORSRules[] | norm])')
  [ "$back" = true ] && echo "結果: 最初の状態に戻りました（再取得で確認）" || echo "結果: 最初の状態と異なります。ここで止めて連絡してください"
fi
fi
```

- コンソールで行う場合: 「アクセス許可」→「Cross-Origin Resource Sharing (CORS)」→「編集」で、既存の配列の最後に次の要素を1つ追加して保存する（既存の要素は消さない）。
  `{"ID":"nakama-media-direct-upload","AllowedOrigins":["https://be-my-style.com","https://www.be-my-style.com"],"AllowedMethods":["PUT"],"AllowedHeaders":["Content-Type","Content-MD5","Content-Disposition"],"ExposeHeaders":[],"MaxAgeSeconds":3600}`
- 再生（`<video src>`）は通常の読み込みなので、GET の CORS は不要。
- 動作の確認は「7. 未確認」の実機確認で行う（CORS が未設定・誤りの場合は、選んだ動画が「アップロードできませんでした」になる。受付の記録は 24時間後に片づけで消える）。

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

- 端末での圧縮の、iPhone・Android の実機での動作（2-2 の方法で確認する）。特に、実際に撮影した HDR（HLG・Dolby Vision）の色、スローモーション、空間オーディオ付きの動画、端末のメモリ・発熱
  - 1000MB 近い動画は、PC での結果（2-3）しかない。端末ごとの上限は設けておらず、処理できない端末では失敗の理由と別の方法を案内する
  - PC の Chrome 159 と Playwright の WebKit では、縦向き・60fps・HDR（合成した HLG 10bit HEVC）・音声なし・PCM 音声・約280MB/4分55秒の動画で確認済み
- iPhone（Safari・ホーム画面のアイコン）・Android（Chrome）・PC での実機の撮影 → アップロード → 再生
- iPhone で HEVC の動画を選んだときに、iOS が変換して容量がどれだけ増えるか（3 を参照）
- iPhone での、100MB を超える動画・高解像度の動画の処理時間と仕上がりの容量。2026-12-31 の利用者の実測は1件だけで、長さ 285.6秒・87.9MB の動画 → 45.3MB・512×910、処理時間 14.8秒。大容量・高解像度でも同じ速さになるとは限らないため、この値から見積もらない
- 書き出しが指定のビットレートを大きく超えたときのやり直しの、iPhone での動作（iPhone で超えた記録はない。PC のブラウザで書き出しの指定を約5倍にして再現して確認した）
- 本番の S3 の CORS 設定後のアップロード（設定前は失敗する）
- 本番の S3 のパブリックアクセスのブロックの状態（以前から未確認。`docs/handover` の Business 本番反映前チェックを参照）
- 長時間・大容量（100MB 近く）のアップロードにかかる時間と、モバイル回線での中断・再試行

## 8. 保存している動画の管理

投稿済みの動画は**期限なしで保存**し、自動では削除しない。

### 8-1. 置き場所

新しくアップロードする動画は、バケットの `nakama/videos/` の下に置く（`BusinessMediaUpload::VIDEO_KEY_PREFIX`）。それより前の動画は移動しない（接頭辞なしのまま、これまでどおり再生できる）。音声・画像・資料は従来どおり。

**本番での確認の記録**（2026-12-31、管理者が実行）

- `storage_report`: 3件・238,620,768 bytes、警告なし
- `storage_audit`: `nakama/videos/` の objects=0、不整合はどれも 0。以前の置き場所の3件は照合の対象外
- 未確認: アプリが実際に使っている IAM の実行主体、本番での `nakama/videos/` への投稿と再生

**デプロイ前に、管理者が次を確認する（見るだけで、何も変更しない。アクセスキーの値は開かない・控えない）。**

| 操作 | 必要な権限（対象は `arn:aws:s3:::be-my-style-bucket/nakama/videos/*`） |
|---|---|
| ブラウザからのアップロード | `s3:PutObject` |
| 検証（存在の確認・部分的な読み取り）・再生 | `s3:GetObject` |
| 取り消し・拒否・片づけでの削除 | `s3:DeleteObject` |

1. AWS コンソール → IAM → ユーザー → アプリ用のユーザー →「許可」タブ。付いているポリシー（グループ経由も含む）の JSON を開く
2. 上の3つ（または `s3:*`）を `Allow` し、`Resource` が `arn:aws:s3:::be-my-style-bucket/*`（または `*`）なら、`nakama/videos/` の下も含まれる
3. 次のどれかがあれば、デプロイせずに止めて相談する: `Resource` が特定のフォルダだけ／関係する `Deny`・`Condition`／「許可の境界」の設定
4. S3 → `be-my-style-bucket` →「アクセス許可」→ バケットポリシーに、上の3つを止める `Deny` がないことを見る（ポリシーなしなら問題ない）

`storage_audit` だけは、`arn:aws:s3:::be-my-style-bucket` への `s3:ListBucket` も使う（無くてもアップロード・再生・削除には影響しない）。

### 8-2. 確認のコマンド（本番サーバー上で管理者が実行。どちらも読み取りだけ）

```bash
# 全体・コミュニティ別の件数と容量、目安を超えたものの警告（DB の参照のみ）
RAILS_ENV=production bundle exec rails business_media:storage_report

# 保存先に残っているファイルと DB の照合（一覧の取得だけ。移動・削除はしない）
RAILS_ENV=production bundle exec rails business_media:storage_audit
```

- コミュニティは ID だけを出す。名前・会員・ファイル名は出さない。`rails "business_media:storage_audit[keys]"` とすると、該当するファイルのキーも出す。
- `storage_audit` は `s3:ListBucket` の権限が必要。無い場合は、その旨を出して終わる。
- 警告の目安は**全体 20GB・1コミュニティ 5GB**（`Business::MediaUploads::StorageReport`）。**超えても投稿は止めない。** 1時間ごとの片づけ（5-4）のログにも、超えている間だけ `[business_media:storage] 警告` の行を出す。メールなどの通知はしない。
- `storage_audit` の見方

| 項目 | 意味 |
|---|---|
| `orphans` | 保存先にあるが、DB に記録がない。下の 8-3 の失敗などで残ったもの |
| `rejected_remains` | 検証で拒否したのに、本体が残っている |
| `missing` | 投稿に付いているのに、本体がない |
| `unprefixed` | 接頭辞を付ける前の動画の件数。ほかのファイルと見分けられないため照合しない |

### 8-3. 【残課題・未実装】保存先の削除に失敗したときの再試行

S3 の削除に失敗したときの再試行は**まだ実装していない**。以下は問題と修正の案。

今の作りでは、S3 からの削除に失敗すると、やり直す手がかりが失われることがある。

| 経路 | 失敗すると |
|---|---|
| 投稿の削除・コミュニティなどの削除（`purge_later`） | Rails の `Blob#purge` は、DB の記録を消してから S3 の本体を消す。後者に失敗すると記録がなく、再試行できない。本番のジョブは Puma の中（AsyncAdapter）で動くため、再起動で失われることもある |
| 送信前の取り消し・送信の失敗・未送信の片づけ・30日後の整理（`purge`） | 同上（再起動の影響を除く） |
| 検証での拒否（`Verify#reject`） | 「拒否」を保存してから本体を消す。失敗しても記録は残るが、30日後の整理まで再試行されない |

**案**: 削除の予定を DB に書いてから消す（アウトボックス方式）。

1. 表 `business_media_deletions` を追加する（`service_name`・`key`（一意）・`byte_size`・`attempts`・`next_attempt_at`・`last_error_class`）
2. NAKAMA の動画・音声の `Blob` が消えるとき、**同じトランザクションの中で**この表に1行書く（`before_destroy`）。`Blob` の削除を通る経路なら、どこから消しても漏れない
3. コミットの後に S3 を削除し、成功したら行を消す（S3 の削除は、すでに無いファイルにも成功を返すため、何度行ってもよい）
4. 残った行は、1時間ごとの片づけが間隔をあけて再試行する。回数の上限で行を捨てることはせず、続くものは警告に出す
5. 拒否も同じ表を使う（この場合は `Blob` の記録が残る）。それ以外の再試行では、消す前に同じキーの `Blob` が無いことを確かめる

**修正の範囲**: マイグレーション1本（表の追加だけ）、`BusinessMediaUpload`・`config/initializers/business_media_uploads.rb`・`Verify`・`Cleanup`、テスト。投稿の画面・Rails 本体の動作・音楽側と歌声側のファイルは対象外。既に残っているファイルは、`storage_audit` の結果を見て別に判断する。

### 8-4. 料金の目安

AWS の公開している価格データ（東京、S3 は 2026-12-14・データ転送は 2026-12-16 公開分）で確認した値。

- 保存: 1GB あたり月 0.025 USD（最初の 50TB）→ 目安の 20GB で月 0.5 USD、5GB で月 0.125 USD
- インターネットへの転送: 1GB あたり 0.114 USD（最初の 10TB）。AWS アカウント全体で毎月 100GB までは無料
- PUT 1,000件あたり 0.0047 USD、GET 10,000件あたり 0.0037 USD

費用の通知（AWS Budgets）は設定していない。金額は実際の利用状況を見て決める。
