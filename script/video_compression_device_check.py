#!/usr/bin/env python3
"""動画の圧縮(business/video_compressor.js)を、本番反映の前に iPhone・Android の実機で試すための確認ページ。

Mac で動かし、同じ Wi-Fi の端末から https://<Mac の IP>:8443/ を開く。Rails・DB・S3 は使わない。
選んだ動画は端末の中だけで処理し、この Mac にも送らない(受け付けるのは GET だけ。下の FILES 以外は返さない。
ページからの通信・フォーム送信は CSP でも禁止する)。ログインや秘密情報の入力はない。
WebCodecs は HTTPS でしか使えないため、その場で証明書を作る(終了時に消す)。端末には警告が出るので、
証明書の SHA-256 フィンガープリントが、起動時に表示したものと同じことを確かめてから開く。
使い方: python3 script/video_compression_device_check.py [ポート]
"""
import hashlib
import http.server
import pathlib
import socket
import ssl
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
LIBRARY = "/vendor/mediabunny/1.66.8/mediabunny.min.js"
FILES = {
    "/video_compressor.js": ROOT / "app/assets/javascripts/business/video_compressor.js",
    "/video_frame_resizer.js": ROOT / "app/assets/javascripts/business/video_frame_resizer.js",
    "/video_encoder_scaler.js": ROOT / "app/assets/javascripts/business/video_encoder_scaler.js",
    LIBRARY: ROOT / ("public" + LIBRARY),
}
# 通信(fetch など)・フォーム送信・外部の読み込みを、ブラウザの側でも禁止する。blob: は端末の中だけの一時的な置き場所。
CSP = ("default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; media-src blob:; worker-src blob:; "
       "connect-src 'none'; form-action 'none'; base-uri 'none'")
PAGE = """<!DOCTYPE html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>動画の圧縮の確認</title>
<style>body{font:16px/1.7 sans-serif;margin:16px;max-width:640px}button{font-size:16px;padding:10px 16px;margin:4px 8px 4px 0}
progress,video{width:100%}video{max-height:60vh;background:#000}pre{white-space:pre-wrap;background:#f1f4f8;padding:12px;border-radius:8px}</style>
<h1 style="font-size:20px">動画の圧縮の確認</h1>
<p>選んだ動画はこの端末の中だけで処理し、どこにも送りません。ログインやパスワードの入力はありません。</p>
<p>100MB を超え 1000MB 以内・5分以内の動画を選んでください。iPhone は写真から選ぶと形式が変わり、容量が増えることがあります（下に出る容量が、実際に受け取った大きさです）。</p>
<p>長くかかるときは、「残り」が出てから 1〜2分で「取り消す」を押してください。それまでの速さから、最後までの時間の見込みが分かります。</p>
<p><input type="file" id="file" accept=".mp4,.mov,.m4v"></p>
<p><button id="go" disabled>圧縮する</button><button id="stop" disabled>取り消す</button></p>
<progress id="bar" max="100" value="0"></progress><pre id="log">確認中…</pre>
<video id="video" controls playsinline hidden></video><p><a id="save" hidden>できた動画を保存する</a></p>
<script src="/video_frame_resizer.js"></script><script src="/video_encoder_scaler.js"></script><script src="/video_compressor.js"></script><script>
var MB = 1048576, $ = function (id) { return document.getElementById(id); }, job = null, url = null, base = '';
function log(text) { $('log').textContent = base + text; }
// 元の動画の解像度・コーデックと、処理の速さ。容量と、解像度・コーデックのどちらが効いているかを見分けるために出す。
async function report(file, percent, seconds) {
  if (!window.Mediabunny) return '';
  var input = new Mediabunny.Input({ source: new Mediabunny.BlobSource(file), formats: Mediabunny.ALL_FORMATS });
  try {
    var video = await input.getPrimaryVideoTrack(), stats = await video.computePacketStats(), duration = await input.computeDuration();
    return '\\n元の映像: ' + (await video.getCodecParameterString()) + ' ' + (await video.getDisplayWidth()) + 'x' + (await video.getDisplayHeight()) +
      ' ' + stats.averagePacketRate.toFixed(1) + 'fps ' + (stats.averageBitrate / 1e6).toFixed(1) + 'Mbps ' + duration.toFixed(1) + '秒' +
      (percent > 0 ? '\\n速さ: 毎秒 ' + (stats.packetCount * percent / 100 / seconds).toFixed(1) + 'コマ / 最後まで続けた場合の見込み ' + (seconds * 100 / percent / 60).toFixed(1) + '分' : '');
  } catch (error) { return '\\n元の映像: 読み取れませんでした'; } finally { input.dispose(); }
}
BusinessVideoCompressor.canEncode().then(function (ok) {
  base = 'ブラウザ: ' + navigator.userAgent + '\\nH.264 の書き出し: ' + (ok ? '対応' : '非対応') +
    '\\n音声の書き出し(AudioEncoder): ' + (window.AudioEncoder ? 'あり' : 'なし') + '\\n';
  log('動画を選んでください'); $('file').onchange = function () {
    var file = $('file').files[0]; $('go').disabled = !file || file.size > 1000 * MB || !!job;
    if (!file || job) return;
    log('選んだ動画: ' + (Math.ceil(file.size / MB * 10) / 10).toFixed(1) + 'MB（' + file.size.toLocaleString() + ' バイト）\\n' + (file.size > 1000 * MB ? '1000MB を超えているため、対象外です（本番でも断ります）' :
      file.size > 100 * MB ? '確認の対象の大きさです' : '100MB 以下です(本番では圧縮せずに添付します。試すことはできます)'));
  };
  $('file').onchange();
});
$('stop').onclick = function () { if (job) job.cancel(); };
$('go').onclick = function () {
  var file = $('file').files[0], started = Date.now(), attempt = started, last = 0, adjusted = 0;
  $('go').disabled = true; $('stop').disabled = false; $('video').hidden = $('save').hidden = true; $('video').removeAttribute('src');
  if (url) URL.revokeObjectURL(url);
  var head = '元: ' + file.name + ' ' + (file.size / MB).toFixed(1) + 'MB\\n'; log(head + '圧縮中…');
  job = BusinessVideoCompressor.compress(file, { libraryUrl: '__LIBRARY__', targetSize: 90 * MB, maxSize: 100 * MB, maxDuration: 300.5,
    onProgress: function (value, remaining) {
      last = value; $('bar').value = value;
      log(head + '圧縮中… ' + value + '%' + (remaining === null ? '' : ' / 残り約' + Math.ceil(remaining / 60) + '分') + (adjusted ? ' / やり直し ' + adjusted + '回目' : ''));
    },
    onAdjust: function () { adjusted += 1; attempt = Date.now(); last = 0; log(head + '容量に収まらない見込みのため、画質を下げてやり直し中…(' + adjusted + '回目)'); } });
  function addReport(percent) {
    report(file, percent, (Date.now() - attempt) / 1000).then(function (text) { $('log').textContent += text; });
  }
  // 段階ごとの時間と、縮小の方法(encoder = 書き出しに任せる / webgl / canvas)。アップロードは、この確認ページでは行わない。
  function stages(stats) {
    return '\\n内訳: 準備 ' + (stats.analyzeMs / 1000).toFixed(1) + '秒（うち試し圧縮 ' + (stats.trialMs / 1000).toFixed(1) + '秒） / 変換 ' + (stats.convertMs / 1000).toFixed(1) + '秒 / できた動画の確認 ' +
      (stats.verifyMs / 1000).toFixed(1) + '秒 / 変換した回数 ' + stats.attempts + '回 / 縮小の方法 ' + (stats.resize || '不明') +
      (stats.directFailure ? '（書き出しに任せる方法は使えず: ' + stats.directFailure + '）' : '');
  }
  var stats = job.stats;
  function seconds() { return ((Date.now() - started) / 1000).toFixed(1) + '秒'; }
  job.promise.then(function (out) {
    url = URL.createObjectURL(out); $('bar').value = 100;
    $('video').onloadedmetadata = function () {
      log(head + '結果: 成功 ' + (out.size / MB).toFixed(1) + 'MB / ' + $('video').videoWidth + 'x' + $('video').videoHeight +
        ' / ' + $('video').duration.toFixed(1) + '秒 / 画質を下げたやり直し ' + adjusted + '回 / かかった時間 ' + seconds() + stages(stats));
      addReport(100);
    };
    $('video').src = url; $('video').hidden = false; $('save').href = url; $('save').download = out.name; $('save').hidden = false;
  }, function (error) {
    if (error.code === 'cancelled') { $('bar').value = 0; log(head + '結果: 取り消しました(' + last + '%) / ' + seconds() + stages(stats)); addReport(last); return; }
    log(head + '結果: 失敗 ' + error.code + '(' + last + '%) / ' + seconds() + '\\n' + (error.cause || ''));
    addReport(last);
  }).then(function () { job = null; $('go').disabled = false; $('stop').disabled = true; });
};
</script></html>""".replace("__LIBRARY__", LIBRARY)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/":
            body, kind = PAGE.encode(), "text/html; charset=utf-8"
        elif self.path in FILES:
            body, kind = FILES[self.path].read_bytes(), "text/javascript; charset=utf-8"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", CSP)
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Server(http.server.ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        pass  # 証明書の警告で端末が接続をやめたとき


def lan_address():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        try:
            probe.connect(("192.0.2.1", 9))  # 経路を調べるだけで、実際には送信しない
            return probe.getsockname()[0]
        except OSError:
            sys.exit("Wi-Fi につながっていません。接続してからやり直してください。")


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8443
    address = lan_address()
    with tempfile.TemporaryDirectory() as directory:
        key, cert = directory + "/key.pem", directory + "/cert.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-keyout", key, "-out", cert,
                        "-subj", "/CN=video-compression-check", "-addext", "subjectAltName=IP:" + address],
                       check=True, stderr=subprocess.DEVNULL)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        server = Server((address, port), Handler)
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
        digest = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pathlib.Path(cert).read_text())).hexdigest().upper()
        pairs = [digest[i:i + 2] for i in range(0, 64, 2)]
        print("同じ Wi-Fi の端末で開く URL: https://%s:%d/" % (address, port))
        print("証明書の名前: video-compression-check")
        print("証明書の SHA-256 フィンガープリント(今回の起動だけのもの):")
        for i in range(0, 32, 8):
            print("  " + " ".join(pairs[i:i + 8]))
        print("端末の警告の画面で証明書の詳細を開き、上の SHA-256 と同じときだけ進んでください。違う・確かめられないときは開かないでください。")
        print("終了は Ctrl+C", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            print("\n終了しました")


if __name__ == "__main__":
    main()
