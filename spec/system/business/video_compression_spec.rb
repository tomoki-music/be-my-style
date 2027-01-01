require "rails_helper"

# 上限を超える動画を、端末(ブラウザ)の中で圧縮してから添付する流れ。
# 実際の 100MB 超の動画は置けないため、上限のほうを小さくして確認する。実際の圧縮は最初の2件だけで行い、
# 失敗・取り消し・画面の読み込み直しは、圧縮の処理(BusinessVideoCompressor.compress)を差し替えて確認する。
# iPhone・Android の実機での確認の代わりにはならない(docs/handover/business_media_attachments.md)。
RSpec.describe "Business 動画の圧縮(ブラウザ)", type: :system, js: true do
  include ActiveJob::TestHelper

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:owner) { create(:customer, name: "オーナー", domain_name: "business", onboarding_done: true) }
  let(:member) { create(:customer, name: "メンバー", domain_name: "business", onboarding_done: true) }
  let(:community) { create(:community, owner: owner, domain: business_domain, name: "制作コミュニティ") }
  let(:project) { Project.create!(community: community, customer: owner, title: "サイト制作") }
  let(:thread_record) { ProjectThread.general_for!(project) }
  let(:fixtures) { Rails.root.join("spec/fixtures/files/business_media") }
  let(:guard_keys) { "Object.keys(sessionStorage).filter(function (key) { return key.indexOf('nakama-compress-body:') === 0; }).length" }

  before do
    [owner, member].each { |customer| CommunityCustomer.find_or_create_by!(community: community, customer: customer) }
    ProjectMember.create!(project: project, customer: member)
    stub_const("BusinessMediaUpload::VIDEO_MAX_SIZE", 300.kilobytes)
    stub_const("BusinessMediaUpload::VIDEO_COMPRESS_TARGET_SIZE", 200.kilobytes)
    stub_const("BusinessMediaUpload::VIDEO_SOURCE_MAX_SIZE", 510.kilobytes)
  end

  def sign_in_via_business_form(customer)
    visit new_business_customer_session_path
    fill_in "customer_email", with: customer.email
    fill_in "customer_password", with: "password"
    click_button "ログインする"
    expect(page).to have_current_path(business_root_path, wait: 10)
  end

  def choose_file(name)
    find(".business-composer__file-input", visible: :all).set(fixtures.join(name).to_s)
  end

  def compress_button
    find("button.business-composer__file-compress", wait: 15)
  end

  def skip_unless_encodable
    supported = page.evaluate_async_script("var done = arguments[0]; BusinessVideoCompressor.canEncode().then(done);")
    skip "この環境のブラウザは H.264 の書き出しに対応していません" unless supported
  end

  # 圧縮の処理を差し替える。pending: 終わらないまま待つ(cancel で止まる) / それ以外: その理由で失敗する。
  def stub_compressor(result)
    page.execute_script(<<~JS, result)
      var result = arguments[0];
      window.compressCalls = 0;
      window.compressCancelled = 0;
      BusinessVideoCompressor.canEncode = function () { return Promise.resolve(true); };
      BusinessVideoCompressor.compress = function (file, options) {
        window.compressCalls += 1;
        var stop;
        var promise = new Promise(function (resolve, reject) {
          stop = reject;
          options.onProgress(42, window.compressRemaining || null);
          if (result !== 'pending') reject({ code: result });
        });
        return { promise: promise, cancel: function () { window.compressCancelled += 1; stop({ code: 'cancelled' }); } };
      };
    JS
  end

  def horizontal_overflow
    page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
  end

  def shot(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    page.save_screenshot(Rails.root.join("tmp/screenshots/#{name}.png").to_s)
  end

  it "選ぶまでは圧縮もアップロードもせず、選ぶと縦向き・音声を保った MP4 を添付できる。本文と返信先は残る" do
    target = ProjectChat.create!(project: project, project_thread: thread_record, customer: owner, body: "返信先の投稿")
    sign_in_via_business_form(member)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)
    skip_unless_encodable

    page.execute_script("BusinessThreadReplies.setById(arguments[0], { silent: true })", target.id.to_s)
    fill_in "business-composer-project_chat", with: "大きい動画です"
    choose_file("large_portrait_60fps.mov")
    expect(page).to have_css(".business-composer__file--media.is-offer", text: "このままでは添付できません", wait: 15)
    expect(BusinessMediaUpload.count).to eq 0
    expect(page.evaluate_script("typeof window.Mediabunny")).to eq "undefined" # 選ぶまでライブラリを読み込まない
    expect(horizontal_overflow).to be <= 0
    shot("video_compress_offer_sp")
    click_button "送信"
    expect(page).to have_css(".business-composer__error", text: "「画質を下げて送信」を選ぶか、取り消してから")
    expect(ProjectChat.count).to eq 1

    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-done", text: "large_portrait_60fps.mp4", wait: 60)
    # 段階ごとの時間と、まだ投稿していないことを伝える。
    expect(find(".business-composer__file--media.is-done").text).to match(/圧縮 \d+秒・アップロード \d+秒）。「送信」を押すと投稿されます/)
    expect(page).to have_no_css(".business-composer__error", visible: :visible) # 送信を止めた理由は残さない
    shot("video_compress_done_sp")
    expect(find_field("business-composer-project_chat").value).to eq "大きい動画です"

    upload = BusinessMediaUpload.last
    expect(upload.byte_size).to be <= 300.kilobytes
    expect(upload.blob.filename.to_s).to eq "large_portrait_60fps.mp4"
    expect(upload.blob.download).to include("avc1", "mp4a")

    click_button "送信"
    expect(page).to have_css(".business-chat-media__status", text: "確認しています", wait: 10)
    expect(ProjectChat.last).to have_attributes(body: "大きい動画です", reply_to_id: target.id)
    perform_enqueued_jobs
    expect(upload.reload).to be_verified
    expect(upload.duration_seconds).to be_within(0.2).of(3)

    visit business_project_thread_path(project, thread_record)
    page.execute_script("var v = document.querySelector('video.business-chat-media__player'); v.preload = 'metadata'; v.load();")
    Timeout.timeout(15) { sleep 0.2 until page.evaluate_script("document.querySelector('video.business-chat-media__player').readyState") >= 1 }
    size = page.evaluate_script("(function (v) { return [v.videoWidth, v.videoHeight]; })(document.querySelector('video.business-chat-media__player'))")
    expect(size).to eq [720, 1280]
  end

  it "元から音声のない動画も圧縮して添付できる" do
    sign_in_via_business_form(member)
    use_desktop_viewport
    visit business_project_thread_path(project, thread_record)
    skip_unless_encodable

    choose_file("large_silent.mp4")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-done", wait: 60)
    data = BusinessMediaUpload.last.blob.download
    expect(data).to include("avc1")
    expect(data).not_to include("mp4a")
  end

  it "圧縮できない理由ごとに案内し、サーバーへは何も送らない。本文は残る" do
    sign_in_via_business_form(member)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)
    fill_in "business-composer-project_chat", with: "本文は残る"

    { "too_large" => ["容量が収まりませんでした", false], "audio" => ["音声を残したまま圧縮できない", false],
      "unsupported" => ["この動画を圧縮できません", false], "failed" => ["圧縮できませんでした", true],
      "stalled" => ["途中で止まりました", true], "interrupted" => ["画面が消えたか、別のアプリに移ったため", true],
      "memory" => ["端末のメモリが足りず", true], "unreadable" => ["動画を読み込めませんでした", false] }.each do |code, (message, retryable)|
      stub_compressor(code)
      choose_file("large_silent.mp4")
      compress_button.click
      expect(page).to have_css(".business-composer__file--media.is-failed", text: message)
      expect(page).to have_css(".business-composer__file--media.is-failed", text: "（記号: #{code}-42）")
      expect(page).to have_css("button.business-composer__file-retry", count: retryable ? 1 : 0)
      shot("video_compress_failed_sp") if code == "too_large"
      if retryable
        find("button.business-composer__file-retry").click
        expect(page).to have_css(".business-composer__file--media.is-failed", text: message)
        expect(page.evaluate_script("window.compressCalls")).to eq 2
      end
      find("button[aria-label='「large_silent.mp4」の添付を取り消す']").click
      expect(page).to have_no_css(".business-composer__file--media")
    end

    # 必要な機能がない端末・1000MB(ここでは 510KB)を超える動画は、圧縮を勧めずに案内だけを出す。
    page.execute_script("BusinessVideoCompressor.canEncode = function () { return Promise.resolve(false); };")
    choose_file("large_silent.mp4")
    expect(page).to have_css(".business-composer__error", text: "この端末・ブラウザでは、この動画を圧縮できません", wait: 15)
    expect(page).to have_no_css(".business-composer__file--media")
    page.execute_script("window.VideoEncoder = undefined;")
    choose_file("large_silent.mp4")
    expect(page).to have_css(".business-composer__error", text: "この端末・ブラウザでは、この動画を圧縮できません")

    expect(BusinessMediaUpload.count).to eq 0
    expect(find_field("business-composer-project_chat").value).to eq "本文は残る"
  end

  it "圧縮する上限を超える動画は受け付けない" do
    stub_const("BusinessMediaUpload::VIDEO_SOURCE_MAX_SIZE", 400.kilobytes)
    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    choose_file("large_silent.mp4")
    expect(page).to have_css(".business-composer__error", text: "圧縮もできません", wait: 15)
    expect(page).to have_no_css(".business-composer__file--media")
  end

  # 本番の値で、容量だけを合わせた空のファイル(ディスクは使わない)を選ぶ。
  it "300MB 近辺と、1000MB の直前・ちょうどの動画は圧縮を勧め、1バイトでも超えるものは実際の容量を出して断る" do
    stub_const("BusinessMediaUpload::VIDEO_MAX_SIZE", 100.megabytes)
    stub_const("BusinessMediaUpload::VIDEO_SOURCE_MAX_SIZE", 1000.megabytes)
    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    stub_compressor("pending")

    Dir.mktmpdir do |directory|
      choose_size = lambda do |size|
        path = File.join(directory, "sized.mp4")
        File.open(path, "wb") { |file| file.truncate(size) }
        find(".business-composer__file-input", visible: :all).set(path)
      end

      [300.megabytes, 301.megabytes, 1_000_000_000, 1000.megabytes - 1, 1000.megabytes].each do |size|
        choose_size.call(size)
        expect(page).to have_css(".business-composer__file--media.is-offer", wait: 15)
        find("button[aria-label='「sized.mp4」の添付を取り消す']").click
        expect(page).to have_no_css(".business-composer__file--media")
      end

      choose_size.call(1000.megabytes + 1)
      expect(page).to have_css(".business-composer__error", text: "「sized.mp4」は1000.1MBで、1000MBを超えているため、圧縮もできません")
      expect(page).to have_css(".business-composer__error", text: "「ファイル」アプリに保存")
      expect(page).to have_no_css(".business-composer__file--media")
    end
  end

  # 書き出しが指定を大きく超える場合への備え。書き出しの指定を3倍に差し替えて再現する。
  it "端末がビットレートの指定を守らず大きく書き出しても、画質を下げてやり直して上限に収める" do
    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    skip_unless_encodable
    page.execute_script(<<~JS)
      window.configured = [];
      var configure = VideoEncoder.prototype.configure;
      VideoEncoder.prototype.configure = function (config) {
        window.configured.push(config.bitrate);
        return configure.call(this, Object.assign({}, config, { bitrate: config.bitrate * 3 }));
      };
    JS

    choose_file("large_portrait_60fps.mov")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-done", wait: 60)
    bitrates = page.evaluate_script("window.configured")
    expect(bitrates.size).to be > 1
    expect(bitrates.last).to be < bitrates.first
    upload = BusinessMediaUpload.last
    expect(upload.byte_size).to be <= 300.kilobytes
    expect(upload.blob.download).to include("avc1", "mp4a")
  end

  # iPhone の AAC は、先頭に再生されない準備用の区間(2112サンプル)がある。shift: 音声全体を前にずらす秒数(撮影後に切り取った動画の代わり)。
  # 元と結果の音声データを、中身のハッシュと、0秒より前の長さで返す。
  def audio_packets_after_compression(shift: 0)
    source = Base64.strict_encode64(fixtures.join("iphone_audio_priming.mov").binread)
    page.driver.browser.manage.timeouts.script_timeout = 60
    page.evaluate_async_script(<<~JS, source, shift)
      var bytes = Uint8Array.from(atob(arguments[0]), function (c) { return c.charCodeAt(0); }), shift = arguments[1], done = arguments[2];
      (async function () {
        var library = document.querySelector('[data-video-compressor-library-url]').dataset.videoCompressorLibraryUrl;
        await new Promise(function (resolve) { var s = document.createElement('script'); s.src = library; s.onload = resolve; document.head.appendChild(s); });
        var MB = Mediabunny;
        function open(file) { return new MB.Input({ source: new MB.BlobSource(file), formats: MB.ALL_FORMATS }); }
        async function audio(file) {
          var list = [], first = null;
          for await (var packet of new MB.EncodedPacketSink(await open(file).getPrimaryAudioTrack()).packets()) {
            if (first === null) first = packet.timestamp;
            list.push(Array.from(new Uint8Array(await crypto.subtle.digest('SHA-1', packet.data))).join());
          }
          return { packets: list, first: first };
        }
        var file = new File([bytes], 'a.mov');
        if (shift) {
          var input = open(file), output = new MB.Output({ format: new MB.MovOutputFormat(), target: new MB.BufferTarget() });
          var tracks = [[await input.getPrimaryVideoTrack(), new MB.EncodedVideoPacketSource('avc'), 0], [await input.getPrimaryAudioTrack(), new MB.EncodedAudioPacketSource('aac'), shift]];
          output.addVideoTrack(tracks[0][1]); output.addAudioTrack(tracks[1][1]);
          await output.start();
          await Promise.all(tracks.map(async function (item) {
            var meta = { decoderConfig: await item[0].getDecoderConfig() };
            for await (var packet of new MB.EncodedPacketSink(item[0]).packets()) await item[1].add(packet.clone({ timestamp: packet.timestamp - item[2] }), meta);
            item[1].close();
          }));
          await output.finalize();
          file = new File([output.target.buffer], 'b.mov');
        }
        var result = await BusinessVideoCompressor.compress(file, { libraryUrl: library, targetSize: 2e6, maxSize: 3e6, maxDuration: 300 }).promise;
        done({ before: await audio(file), after: await audio(result) });
      })().catch(function (error) { done({ error: String(error && error.stack) }); });
    JS
  end

  describe "AAC の音声の写し方" do
    before do
      sign_in_via_business_form(member)
      visit business_project_thread_path(project, thread_record)
      skip_unless_encodable
    end

    it "先頭の再生されない準備用の区間も含めて、元の音声データと完全に同じになる" do
      result = audio_packets_after_compression
      expect(result["error"]).to be_nil
      expect(result["before"]["first"]).to be_within(0.001).of(-0.044)
      expect(result["after"]).to eq(result["before"])
    end

    it "切り取って隠れている長い音声は、できた動画に残さない" do
      result = audio_packets_after_compression(shift: 1)
      expect(result["error"]).to be_nil
      expect(result["before"]["first"]).to be < -1
      expect(result["after"]["first"]).to be > -0.05
      expect(result["before"]["packets"]).to end_with(*result["after"]["packets"])
    end
  end

  # 縮小を書き出しに任せる方法(BusinessVideoEncoderScaler)。縦向き・60fps の動画を圧縮し、通知された段階・切り替えと結果を返す。
  # fault: 元の大きさのコマを渡されたときの、端末の不具合の代わり。error: 失敗 / late: 途中で失敗 / crop: 縮小せず切り抜く /
  #        hang: 返事をしない / cancel: 最初のコマで利用者が取り消す
  def compress_directly(fault = nil)
    source = Base64.strict_encode64(fixtures.join("large_portrait_60fps.mov").binread)
    page.execute_script(<<~JS, source, fault)
      var bytes = Uint8Array.from(atob(arguments[0]), function (c) { return c.charCodeAt(0); }), fault = arguments[1];
      var encoder = VideoEncoder.prototype, configure = encoder.configure, encode = encoder.encode, flush = encoder.flush;
      var size, direct = 0, resized = 0, events = [], job, clock = Date.now;
      encoder.configure = function (config) { size = [config.width, config.height]; return configure.call(this, config); };
      encoder.flush = function () { return fault === 'hang' && direct && !resized ? new Promise(function () {}) : flush.call(this); };
      encoder.encode = function (frame, options) {
        if (frame.codedWidth === size[0]) { resized += 1; return encode.call(this, frame, options); }
        direct += 1;
        if (fault === 'error' || (fault === 'late' && direct > 60)) throw new Error('encoder');
        if (fault === 'hang') { Date.now = function () { return clock() + 30000; }; return; }
        if (fault === 'cancel') job.cancel();
        if (fault !== 'crop') return encode.call(this, frame, options);
        var canvas = new OffscreenCanvas(size[0], size[1]);
        canvas.getContext('2d').drawImage(frame, 0, 0);
        var cropped = new VideoFrame(canvas, { timestamp: frame.timestamp, duration: frame.duration });
        encode.call(this, cropped, options);
        cropped.close();
      };
      job = BusinessVideoCompressor.compress(new File([bytes], 'a.mov'), {
        libraryUrl: document.querySelector('[data-video-compressor-library-url]').dataset.videoCompressorLibraryUrl,
        targetSize: 2e6, maxSize: 3e6, maxDuration: 300,
        onStage: function (stage) { events.push(stage); }, onFallback: function (reason) { Date.now = clock; events.push('fallback:' + reason); }
      });
      function finish(result) { window.directResult = Object.assign(result, { events: events, stats: job.stats, resized: resized }); }
      job.promise.then(async function (file) {
        var video = document.createElement('video');
        await new Promise(function (resolve, reject) { video.onloadeddata = resolve; video.onerror = reject; video.src = URL.createObjectURL(file); });
        finish({ size: [video.videoWidth, video.videoHeight] });
      }).catch(function (error) { setTimeout(function () { finish({ failure: error.code || String(error) }); }, 500); });
    JS
    Timeout.timeout(60) { sleep 0.2 until page.evaluate_script("!!window.directResult") }
    page.evaluate_script("window.directResult")
  end

  describe "縮小を書き出しに任せる方法" do
    before do
      sign_in_via_business_form(member)
      visit business_project_thread_path(project, thread_record)
      skip_unless_encodable
    end

    it "使える端末では、1コマずつの縮小をせずに、正しい向き・大きさの動画を作る" do
      result = compress_directly
      expect(result).to include("size" => [720, 1280], "events" => %w[prepare convert verify], "resized" => 0)
      expect(result["stats"]).to include("attempts" => 1, "resize" => "encoder", "directFailure" => nil)
    end

    { "error" => "failed", "late" => "failed", "crop" => "mismatch", "hang" => "stalled" }.each do |fault, reason|
      it "使えないとき(#{fault})は、理由を伝えて別の方法に1回だけ切り替える" do
        result = compress_directly(fault)
        expect(result).to include("size" => [720, 1280])
        expect(result["events"].count { |event| event.start_with?("fallback") }).to eq 1
        expect(result["events"]).to include("fallback:#{reason}")
        expect(result["stats"]).to include("attempts" => 2, "directFailure" => reason)
        expect(result["stats"]["resize"]).to be_in(%w[webgl canvas])
      end
    end

    it "取り消したときは、別の方法で再開しない" do
      result = compress_directly("cancel")
      expect(result).to include("failure" => "cancelled", "events" => %w[prepare], "resized" => 0)
      expect(result["stats"]).to include("attempts" => 1)
    end

    it "HDR の動画と、画素が正方形でない動画には使わない" do
      results = page.evaluate_async_script(<<~JS)
        var done = arguments[0];
        function video(hdr, squareWidth) {
          function value(result) { return function () { return Promise.resolve(result); }; }
          return { hasHighDynamicRange: value(hdr), getCodedWidth: value(1440), getCodedHeight: value(1080),
            getSquarePixelWidth: value(squareWidth), getSquarePixelHeight: value(1080) };
        }
        Promise.all([video(false, 1440), video(true, 1440), video(false, 1920)].map(BusinessVideoEncoderScaler.canScale)).then(done);
      JS
      expect(results).to eq [true, false, false]
    end
  end

  it "圧縮・アップロードの段階と、別の方法に切り替えた理由を分けて表示する" do
    sign_in_via_business_form(member)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)
    page.execute_script(<<~JS)
      BusinessVideoCompressor.canEncode = function () { return Promise.resolve(true); };
      BusinessVideoCompressor.compress = function (file, options) {
        window.stages = options;
        return { promise: new Promise(function (resolve, reject) { window.finishCompression = resolve; window.failCompression = reject; }), cancel: function () {} };
      };
    JS
    choose_file("large_silent.mp4")
    compress_button.click
    row = ".business-composer__file--media.is-compressing"
    expect(page).to have_css(row, text: "圧縮の準備中")
    page.execute_script("stages.onStage('convert'); stages.onProgress(30, null);")
    expect(page).to have_css(row, text: /圧縮中.*30%/m)
    page.execute_script("stages.onFallback('stalled'); stages.onStage('prepare'); stages.onStage('convert');")
    expect(page).to have_css(row, text: /速い方法が途中で進まなくなったため、別の方法で初めからやり直しています。圧縮中.*0%/m)
    expect(horizontal_overflow).to be <= 0
    shot("video_compress_fallback_sp")
    page.execute_script("stages.onStage('verify')")
    expect(page).to have_css(row, text: "圧縮した動画を確認中")
    page.execute_script("failCompression({ code: 'failed' })")
    expect(page).to have_css(".business-composer__file--media.is-failed", text: "（記号: failed-0-stalled）")

    page.execute_script("XMLHttpRequest.prototype.send = function () {};") # 受付の返事を待つ間
    find("button.business-composer__file-retry").click
    expect(page).to have_css(row, text: "圧縮の準備中")
    page.execute_script("finishCompression(new File(['x'], 'large_silent.mp4', { type: 'video/mp4' }))")
    expect(page).to have_css(".business-composer__file--media.is-uploading", text: "圧縮が終わりました。アップロードの準備中")
  end

  # 縮小の処理(BusinessVideoFrameResizer)。左が赤・右が青の横長のコマに回転(90度)を付けて流し、縮小した結果の上下の色を集める。
  # 標準の処理(2D canvas)をわざと遅くして、WebGL が選ばれる状態を作る。broken: WebGL の描画が失敗して真っ黒になる端末。
  def resize_frames(frame_rate: nil, broken: false)
    page.driver.browser.manage.timeouts.script_timeout = 60
    page.evaluate_async_script(<<~JS, frame_rate, broken)
      var frameRate = arguments[0], broken = arguments[1], done = arguments[2];
      (async function () {
        var library = document.querySelector('[data-video-compressor-library-url]').dataset.videoCompressorLibraryUrl;
        await new Promise(function (resolve) { var s = document.createElement('script'); s.src = library; s.onload = resolve; document.head.appendChild(s); });
        var source = new OffscreenCanvas(320, 180), context = source.getContext('2d'), calls = { canvas: 0, webgl: 0 };
        context.fillStyle = 'red'; context.fillRect(0, 0, 160, 180); context.fillStyle = 'blue'; context.fillRect(160, 0, 160, 180);
        if (!new OffscreenCanvas(8, 8).getContext('webgl')) return done({ unavailable: true });
        var draw = OffscreenCanvasRenderingContext2D.prototype.drawImage;
        OffscreenCanvasRenderingContext2D.prototype.drawImage = function () {
          if (this.canvas.width === 90) { calls.canvas += 1; for (var until = performance.now() + 30; performance.now() < until;); }
          return draw.apply(this, arguments);
        };
        var drawArrays = WebGLRenderingContext.prototype.drawArrays;
        WebGLRenderingContext.prototype.drawArrays = function () {
          calls.webgl += 1;
          if (broken) this.clear(this.COLOR_BUFFER_BIT); else drawArrays.apply(this, arguments);
        };
        var resizer = BusinessVideoFrameResizer.start(Mediabunny, { frameRate: frameRate });
        var probe = new OffscreenCanvas(90, 160).getContext('2d', { willReadFrequently: true }), colors = {}, sizes = {};
        for (var i = 0; i < 100; i += 1) {
          var sample = new Mediabunny.VideoSample(source, { timestamp: i / 60, duration: 1 / 60, rotation: 90 });
          var result = await sample.transform({ width: 90, height: 160, fit: 'fill', alpha: 'discard' });
          var frame = result.toVideoFrame();
          draw.call(probe, frame, 0, 0);
          var key = [20, 140].map(function (y) { var p = probe.getImageData(45, y, 1, 1).data; return p[0] > 150 && p[2] < 100 ? 'red' : p[2] > 150 && p[0] < 100 ? 'blue' : 'other'; }).join('/');
          colors[key] = (colors[key] || 0) + 1;
          sizes[frame.displayWidth + 'x' + frame.displayHeight + (Math.abs(result.timestamp - i / 60) < 1e-6 ? '' : ' time')] = true;
          frame.close(); result.close(); sample.close();
        }
        var method = resizer.method();
        resizer.release();
        done({ method: method, colors: colors, sizes: Object.keys(sizes), calls: calls });
      })().catch(function (error) { done({ error: String(error && error.stack) }); });
    JS
  end

  describe "縮小の方法の選び方" do
    before do
      sign_in_via_business_form(member)
      visit business_project_thread_path(project, thread_record)
    end

    it "WebGL のほうが速ければ切り替え、色・向き・大きさ・時刻は標準の処理と変わらない" do
      result = resize_frames
      skip "この環境のブラウザは WebGL に対応していません" if result["unavailable"]
      expect(result).to include("method" => "webgl", "colors" => { "red/blue" => 100 }, "sizes" => ["90x160"])
      expect(result["calls"]["canvas"]).to be < 55
    end

    it "WebGL の結果が正しくない端末では、標準の処理だけを使う(真っ黒なコマを出さない)" do
      result = resize_frames(broken: true)
      skip "この環境のブラウザは WebGL に対応していません" if result["unavailable"]
      expect(result).to include("method" => "canvas", "colors" => { "red/blue" => 100 }, "sizes" => ["90x160"])
    end

    it "60fps を 30fps に落とすとき、捨てるコマは縮小しない" do
      result = resize_frames(frame_rate: 30)
      skip "この環境のブラウザは WebGL に対応していません" if result["unavailable"]
      expect(result).to include("colors" => { "red/blue" => 100 }, "sizes" => ["90x160"])
      expect(result["calls"].values.sum).to be_between(50, 60) # 100コマのうち50コマ分と、見比べ・丸めの分
    end
  end

  it "動画の読み込みが返事をしなくなっても取り消しにすぐ応じ、もう一度圧縮できる" do
    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    skip_unless_encodable
    page.execute_script(<<~JS)
      var originals = { arrayBuffer: Blob.prototype.arrayBuffer, stream: Blob.prototype.stream };
      Blob.prototype.arrayBuffer = function () { return new Promise(function () {}); };
      Blob.prototype.stream = function () { return new ReadableStream({}); };
      window.restoreBlob = function () { Object.assign(Blob.prototype, originals); };
      var compress = BusinessVideoCompressor.compress;
      BusinessVideoCompressor.compress = function (file, options) {
        var job = compress(file, options);
        job.promise.catch(function (error) { window.lastFailure = error.code; });
        return job;
      };
    JS
    choose_file("large_silent.mp4")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-compressing")
    find("button[aria-label='「large_silent.mp4」の添付を取り消す']").click
    Timeout.timeout(5) { sleep 0.1 until page.evaluate_script("window.lastFailure") == "cancelled" }

    page.execute_script("window.restoreBlob()")
    choose_file("large_silent.mp4")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-done", wait: 60)
  end

  it "スレッドで圧縮中に画面が読み込み直されたら、動画が添付されていないことを伝え、本文は下書きから戻す" do
    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    stub_compressor("pending")
    fill_in "business-composer-project_chat", with: "下書きの本文"
    choose_file("large_silent.mp4")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-compressing")
    expect(page.evaluate_script("Object.keys(sessionStorage).map(function (key) { return sessionStorage.getItem(key); }).join()")).not_to include("下書きの本文")
    visit business_project_thread_path(project, thread_record)
    expect(page).to have_css(".business-composer__error", text: "動画は添付されていません")
    expect(find_field("business-composer-project_chat").value).to eq "下書きの本文"
  end

  it "圧縮中は進み具合を出して送信を止め、取り消すと処理も止まる" do
    sign_in_via_business_form(member)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)
    stub_compressor("pending")
    fill_in "business-composer-project_chat", with: "取り消しの確認"
    choose_file("large_silent.mp4")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-compressing", text: "42%")
    expect(horizontal_overflow).to be <= 0
    shot("video_compress_progress_sp")
    click_button "送信"
    expect(page).to have_css(".business-composer__error", text: "圧縮とアップロードが終わるまで")

    find("button[aria-label='「large_silent.mp4」の添付を取り消す']").click
    expect(page).to have_no_css(".business-composer__file--media")
    expect(page.evaluate_script("window.compressCancelled")).to eq 1
    expect(BusinessMediaUpload.count).to eq 0
    click_button "送信"
    expect(page).to have_text("取り消しの確認", wait: 10)
    expect(ProjectChat.last.body).to eq "取り消しの確認"
  end

  it "残り時間の見込みを出し、長くかかる見込みのときは、ほかの方法も案内する" do
    sign_in_via_business_form(member)
    use_mobile_viewport
    visit business_project_thread_path(project, thread_record)
    stub_compressor("pending")
    page.execute_script("window.compressRemaining = 25 * 60;")
    choose_file("large_silent.mp4")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-compressing", text: "42%・残り約25分")
    expect(page).to have_css(".business-composer__file-status", text: "この端末では時間がかかります")
    expect(horizontal_overflow).to be <= 0
    shot("video_compress_slow_sp")
    find("button[aria-label='「large_silent.mp4」の添付を取り消す']").click

    page.execute_script("window.compressRemaining = 30;")
    choose_file("large_silent.mp4")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-compressing", text: "42%・残り1分以内")
    expect(page).to have_no_css(".business-composer__file-status", text: "時間がかかります")
  end

  it "取り消した後の再試行は、前の復号・書き出しを手放してから始める" do
    sign_in_via_business_form(member)
    visit business_project_thread_path(project, thread_record)
    skip_unless_encodable
    page.execute_script(<<~JS)
      window.encoders = { open: 0, max: 0 };
      var Original = VideoEncoder;
      window.VideoEncoder = new Proxy(Original, { construct: function (target, args) {
        var encoder = new target(args[0]);
        var close = encoder.close;
        var closed = false;
        window.encoders.open += 1;
        window.encoders.max = Math.max(window.encoders.max, window.encoders.open);
        encoder.close = function () { if (!closed) { closed = true; window.encoders.open -= 1; } return close.call(encoder); };
        return encoder;
      } });
    JS
    2.times do
      choose_file("large_portrait_60fps.mov")
      compress_button.click
      Timeout.timeout(30) { sleep 0.05 until page.evaluate_script("window.encoders.open") == 1 }
      find("button[aria-label='「large_portrait_60fps.mov」の添付を取り消す']").click
    end
    choose_file("large_portrait_60fps.mov")
    compress_button.click
    expect(page).to have_css(".business-composer__file--media.is-done", wait: 60)
    expect(page.evaluate_script("window.encoders")).to eq("open" => 0, "max" => 1)
  end

  # 個別メッセージは下書きの無い入力欄。圧縮を取り消した・失敗したときも、入力した本文は画面に残る。
  describe "個別メッセージの本文" do
    let(:conversation) { BusinessDirectConversation.find_or_start!(owner, member) }
    let(:body_field) { find(".business-composer__textarea") }

    before do
      conversation
      sign_in_via_business_form(owner)
      use_mobile_viewport
      visit business_direct_message_path(conversation)
    end

    def compress_with(result, body)
      stub_compressor(result)
      body_field.set(body)
      choose_file("large_silent.mp4")
      compress_button.click
    end

    def remove_file
      find("button[aria-label='「large_silent.mp4」の添付を取り消す']").click
      expect(page).to have_no_css(".business-composer__file--media")
    end

    it "圧縮を取り消しても残り、そのまま送信できる" do
      compress_with("pending", "取り消しても残る本文")
      expect(page).to have_css(".business-composer__file--media.is-compressing")
      remove_file
      expect(page.evaluate_script("window.compressCancelled")).to eq 1
      expect(body_field.value).to eq "取り消しても残る本文"

      click_button "送信"
      expect(page).to have_css(".ba-bubble__body", text: "取り消しても残る本文", wait: 10)
      expect(BusinessMediaUpload.count).to eq 0
    end

    it "圧縮に失敗しても、再試行・取り消しの後まで残る" do
      compress_with("failed", "失敗しても残る本文")
      expect(page).to have_css(".business-composer__file--media.is-failed", text: "圧縮できませんでした")
      expect(body_field.value).to eq "失敗しても残る本文"
      find("button.business-composer__file-retry").click
      expect(page).to have_css(".business-composer__file--media.is-failed")
      expect(page.evaluate_script("window.compressCalls")).to eq 2
      remove_file
      expect(body_field.value).to eq "失敗しても残る本文"
      expect(BusinessMediaUpload.count).to eq 0
    end

    it "圧縮中に画面が読み込み直されても、本文を戻す" do
      compress_with("pending", "読み込み直しても残る本文")
      expect(page).to have_css(".business-composer__file--media.is-compressing")
      visit business_direct_message_path(conversation)
      expect(body_field.value).to eq "読み込み直しても残る本文"
      expect(page).to have_css(".business-composer__error", text: "本文を戻しました")
    end
  end

  # 下書きの無い入力欄(お知らせ)で、圧縮している間だけ本文を守る。
  describe "圧縮中の本文の保護(お知らせ)" do
    let(:field) { "business-composer-community_post" }

    before do
      sign_in_via_business_form(owner)
      use_desktop_viewport
      visit business_community_path(community)
      stub_compressor("pending")
    end

    def start_compression(body)
      fill_in field, with: body
      expect(page.evaluate_script(guard_keys)).to eq 0 # 圧縮していないときは保存しない
      choose_file("large_silent.mp4")
      compress_button.click
      expect(page).to have_css(".business-composer__file--media.is-compressing")
      expect(page.evaluate_script(guard_keys)).to eq 1
    end

    it "圧縮中に画面が読み込み直されたら本文を戻し、2回目は戻さない" do
      start_compression("守りたいお知らせ")
      fill_in field, with: "守りたいお知らせ(追記)"
      visit business_community_path(community)
      expect(find_field(field).value).to eq "守りたいお知らせ(追記)"
      expect(page).to have_css(".business-composer__error", text: "本文を戻しました")
      visit business_community_path(community)
      expect(find_field(field).value).to eq ""
    end

    it "取り消して送信した本文は、あとから戻らない" do
      start_compression("送信するお知らせ")
      find("button[aria-label='「large_silent.mp4」の添付を取り消す']").click
      expect(page.evaluate_script(guard_keys)).to eq 0
      click_button "お知らせを投稿"
      expect(page).to have_text("送信するお知らせ", wait: 10)
      visit business_community_path(community)
      expect(find_field(field).value).to eq ""
    end

    it "別の会員には戻さず、保存した本文も消す" do
      start_compression("オーナーの書きかけ")
      page.execute_script("window.dispatchEvent(new Event('pagehide'))")
      stored = page.evaluate_script("Object.keys(sessionStorage).filter(function (key) { return key.indexOf('nakama-compress-body:') === 0; })[0]")
      page.execute_script("var key = arguments[0]; sessionStorage.setItem(key.replace(/:v1:\\d+:/, ':v1:999999:'), sessionStorage.getItem(key)); sessionStorage.removeItem(key);", stored)
      visit business_community_path(community)
      expect(find_field(field).value).to eq ""
      expect(page.evaluate_script(guard_keys)).to eq 0
    end

    it "ログアウトすると、保存した本文を消す" do
      start_compression("ログアウト前の書きかけ")
      page.execute_script(<<~JS)
        var link = document.createElement('a');
        link.href = '/business/customers/sign_out';
        link.setAttribute('data-method', 'delete');
        link.addEventListener('click', function (event) { event.preventDefault(); event.stopPropagation(); });
        document.body.appendChild(link);
        link.click();
      JS
      expect(page.evaluate_script(guard_keys)).to eq 0
    end
  end
end
