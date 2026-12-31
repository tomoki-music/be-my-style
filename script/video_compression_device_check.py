#!/usr/bin/env python3
"""動画の圧縮(business/video_compressor.js)を、本番反映の前に iPhone・Android の実機で試すための確認ページ。

Mac で動かし、同じ Wi-Fi の端末から https://<Mac の IP>:8443/ を開く。Rails・DB・S3 は使わない。
選んだ動画は端末の中だけで処理し、この Mac にも送らない(受け付けるのは GET だけ。下の FILES 以外は返さない)。
WebCodecs は HTTPS でしか使えないため、その場で証明書を作る(終了時に消す)。
使い方: python3 script/video_compression_device_check.py [ポート]
"""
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
    LIBRARY: ROOT / ("public" + LIBRARY),
}
PAGE = """<!DOCTYPE html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>動画の圧縮の確認</title>
<style>body{font:16px/1.7 sans-serif;margin:16px;max-width:640px}button{font-size:16px;padding:10px 16px;margin:4px 8px 4px 0}
progress,video{width:100%}video{max-height:60vh;background:#000}pre{white-space:pre-wrap;background:#f1f4f8;padding:12px;border-radius:8px}</style>
<h1 style="font-size:20px">動画の圧縮の確認</h1>
<p>選んだ動画はこの端末の中だけで処理し、どこにも送りません。</p>
<p><input type="file" id="file" accept=".mp4,.mov,.m4v"></p>
<p><button id="go" disabled>圧縮する</button><button id="stop" disabled>取り消す</button></p>
<progress id="bar" max="100" value="0"></progress><pre id="log">確認中…</pre>
<video id="video" controls playsinline hidden></video><p><a id="save" hidden>できた動画を保存する</a></p>
<script src="/video_compressor.js"></script><script>
var MB = 1048576, $ = function (id) { return document.getElementById(id); }, job = null, url = null, base = '';
function log(text) { $('log').textContent = base + text; }
BusinessVideoCompressor.canEncode().then(function (ok) {
  base = 'ブラウザ: ' + navigator.userAgent + '\\nH.264 の書き出し: ' + (ok ? '対応' : '非対応') +
    '\\n音声の書き出し(AudioEncoder): ' + (window.AudioEncoder ? 'あり' : 'なし') + '\\n';
  log('動画を選んでください'); $('file').onchange = function () { $('go').disabled = !$('file').files[0]; };
  $('file').onchange();
});
$('stop').onclick = function () { if (job) job.cancel(); };
$('go').onclick = function () {
  var file = $('file').files[0], started = Date.now(), last = 0;
  $('go').disabled = true; $('stop').disabled = false; $('video').hidden = $('save').hidden = true; $('video').removeAttribute('src');
  if (url) URL.revokeObjectURL(url);
  var head = '元: ' + file.name + ' ' + (file.size / MB).toFixed(1) + 'MB\\n'; log(head + '圧縮中…');
  job = BusinessVideoCompressor.compress(file, { libraryUrl: '__LIBRARY__', targetSize: 90 * MB, maxSize: 100 * MB, maxDuration: 300.5,
    onProgress: function (value) { last = value; $('bar').value = value; } });
  function seconds() { return ((Date.now() - started) / 1000).toFixed(1) + '秒'; }
  job.promise.then(function (out) {
    url = URL.createObjectURL(out); $('bar').value = 100;
    $('video').onloadedmetadata = function () {
      log(head + '結果: 成功 ' + (out.size / MB).toFixed(1) + 'MB / ' + $('video').videoWidth + 'x' + $('video').videoHeight +
        ' / ' + $('video').duration.toFixed(1) + '秒 / かかった時間 ' + seconds());
    };
    $('video').src = url; $('video').hidden = false; $('save').href = url; $('save').download = out.name; $('save').hidden = false;
  }, function (error) {
    log(head + '結果: 失敗 ' + error.code + '(' + last + '%) / ' + seconds() + '\\n' + (error.cause || ''));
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
            return "127.0.0.1"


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
        server = Server(("0.0.0.0", port), Handler)
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
        print("同じ Wi-Fi の端末で開いてください: https://%s:%d/ (終了は Ctrl+C)" % (address, port), flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            print("\n終了しました")


if __name__ == "__main__":
    main()
