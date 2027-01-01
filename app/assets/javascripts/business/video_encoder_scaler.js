// NAKAMA の動画の圧縮(business/video_compressor.js)で、縮小を端末の H.264 の書き出しに任せる方法。復号したコマを canvas・GPU の
// 描画に通さずに渡すため、iPhone では1コマずつ縮小する方法(business/video_frame_resizer.js)より大幅に速い。
// - 書き出しの設定の大きさだけを小さくする。コマと設定の大きさが違うとき、書き出しが縮小するのは WebCodecs の決まり。
//   ただし守られない端末もありうるため、呼び出し元が compare で元の動画と見比べてから使う
// - 回転は画素に焼き込まず、元の動画と同じ印で残す。色の変換も行われないため、HDR の動画には使わない
// - 大きさは Mediabunny の公式の差し込み口(registerEncoder の supports)で変える。ライブラリもブラウザの機能も書き換えない
// 使い方: if (await BusinessVideoEncoderScaler.canScale(video)) { var scaler = BusinessVideoEncoderScaler.start(Mediabunny, 長辺); …変換…; scaler.release(); }
(function () {
  'use strict';

  var COMPARE_WIDTH = 360;
  var COMPARE_SIZE = 32;
  var MAX_DIFFERENCE = 8;   // 色の差の平均がこれ以内なら同じとみなす(0〜255)。圧縮の劣化と、コマの選び方の1コマ分の差を含む

  var active = null;        // 圧縮は同時に1本だけ
  var installedFor = null;

  function install(MB) {
    if (installedFor === MB) return;
    installedFor = MB;
    class ScaledConfig extends MB.CustomVideoEncoder {
      // ライブラリが書き出しの設定を決めるたびに呼ばれる。大きさだけを変え、書き出し自体はライブラリの標準の処理に任せる(常に false)。
      static supports(codec, config) {
        if (active) active.scale(config);
        return false;
      }
    }
    MB.registerEncoder(ScaledConfig);
    // ライブラリが「縮小なしでは書き出せない」と判断すると、黙って元の大きさの canvas を通す(遅く、メモリも使う)。その場合は失敗させる。
    MB.registerVideoSampleTransformer(function () {
      if (active) throw new Error('the encoder cannot take decoded frames directly');
      return null;
    });
  }

  // 縮小が必要な動画のうち、この方法を使えるもの。縦横比が正方形でない画素の動画は、標準の処理で直す必要がある。
  async function canScale(video) {
    return !(await video.hasHighDynamicRange()) &&
      (await video.getSquarePixelWidth()) === (await video.getCodedWidth()) &&
      (await video.getSquarePixelHeight()) === (await video.getCodedHeight());
  }

  function start(MB, longEdge) {
    var scaler = {
      scale: function (config) {
        var ratio = Math.min(1, longEdge / Math.max(config.width, config.height));
        config.width = config.displayWidth = Math.max(2, Math.round(config.width * ratio / 2) * 2);
        config.height = config.displayHeight = Math.max(2, Math.round(config.height * ratio / 2) * 2);
      },
      release: function () { if (active === scaler) active = null; }
    };
    install(MB);
    active = scaler;
    return scaler;
  }

  // 元の動画とできた動画の同じ時刻のコマを、向きをそろえて見比べる。切り抜き・向き違い・真っ黒・色の範囲の取り違えを見つける。
  // times: できた動画での時刻(秒)。offset: 元の動画での時刻との差(秒)。
  async function compare(MB, source, result, times, offset) {
    var canvas = document.createElement('canvas');
    canvas.width = canvas.height = COMPARE_SIZE;
    var context = canvas.getContext('2d', { willReadFrequently: true });

    async function pixels(sink, time) {
      var wrapped = await sink.getCanvas(time);
      if (!wrapped) return null;
      context.drawImage(wrapped.canvas, 0, 0, COMPARE_SIZE, COMPARE_SIZE);
      return context.getImageData(0, 0, COMPARE_SIZE, COMPARE_SIZE).data;
    }

    var before = new MB.CanvasSink(source, { width: COMPARE_WIDTH, poolSize: 1 });
    var after = new MB.CanvasSink(result, { width: COMPARE_WIDTH, poolSize: 1 });
    for (var i = 0; i < times.length; i += 1) {
      var expected = await pixels(before, times[i] + offset);
      if (!expected) continue;
      var actual = await pixels(after, times[i]);
      if (!actual) return false;
      var difference = 0;
      for (var j = 0; j < expected.length; j += 1) difference += Math.abs(expected[j] - actual[j]); // 透明度は両方 255
      if (difference / (COMPARE_SIZE * COMPARE_SIZE * 3) > MAX_DIFFERENCE) return false;
    }
    return true;
  }

  window.BusinessVideoEncoderScaler = { canScale: canScale, start: start, compare: compare };
})();
