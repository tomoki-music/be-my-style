// NAKAMA の動画の圧縮(business/video_compressor.js)で、1コマずつ縮小する処理。端末での圧縮の時間の大半を占めるため、分けて速くする。
// Mediabunny の公式の差し込み口(registerVideoSampleTransformer)を使い、ライブラリ自体は書き換えない。
// - 60fps などを 30fps に落とすとき、ライブラリは「縮小してから捨てる」。捨てるコマは縮小せず、直前の結果を使い回す
// - iPhone・Mac の Safari(WebKit)では、標準の 2D canvas での縮小は、結果をコマとして取り出すところが遅い。WebGL のほうが
//   速い端末・動画では WebGL で縮小する。HDR の動画など WebGL のほうが遅い組み合わせもあるため、名前やバージョンでは決めず、
//   始めの数秒で両方を試して決める。次のどれかなら標準の処理のまま(画質・向きの保証を優先):
//   WebGL が使えない / 結果(色・向き)が標準の処理と一致しない / 速くならない / 途中で WebGL が使えなくなった
// - 見比べが終わるまでに出力するコマは、標準の処理の結果だけを使う
// 使い方: var resizer = BusinessVideoFrameResizer.start(Mediabunny, { frameRate: 30 または null }); …変換…; resizer.release();
(function () {
  'use strict';

  var COMPARE_EVERY = 15;   // 見比べられるコマ(真っ暗・単色でない)が出るまで、この間隔で試す
  var COMPARE_SIZE = 32;
  var MIN_CONTRAST = 40;    // どの色の濃淡の差もこれより小さいコマでは、色・向きを見比べられない(0〜255)
  var MAX_DIFFERENCE = 6;   // 色の差の平均がこれ以内なら同じとみなす(0〜255)
  var TRIAL_SKIP = 8;       // 切り替えた直後は、前の処理の残りが混ざるので測らない
  var TRIAL_FRAMES = 32;
  var REQUIRED_GAIN = 0.9;  // 標準の処理の、この割合より短い時間で済むときだけ WebGL にする

  var active = null;        // 圧縮は同時に1本だけ
  var installedFor = null;

  function install(MB) {
    if (installedFor === MB) return;
    installedFor = MB;
    MB.registerVideoSampleTransformer(function (sample, description) {
      return active ? active.transform(sample, description) : null;
    });
  }

  // 縮小しながら、回転を画素に焼き込む。出力の1画素につき元の4か所を読み、2倍を超える縮小でもちらつきを抑える。
  var VERTEX = 'attribute vec2 p; uniform mat2 turn; uniform vec2 tap; varying vec2 a; varying vec2 b; varying vec2 c; varying vec2 d;' +
    'vec2 at(vec2 q) { return (turn * q) * 0.5 + 0.5; }' +
    'void main() { a = at(p - tap); b = at(p + tap); c = at(p + vec2(tap.x, -tap.y)); d = at(p + vec2(-tap.x, tap.y));' +
    ' gl_Position = vec4(p.x, -p.y, 0.0, 1.0); }';
  var FRAGMENT = 'precision highp float; varying vec2 a; varying vec2 b; varying vec2 c; varying vec2 d; uniform sampler2D image;' +
    'void main() { gl_FragColor = vec4((texture2D(image, a).rgb + texture2D(image, b).rgb + texture2D(image, c).rgb + texture2D(image, d).rgb) * 0.25, 1.0); }';

  // WebGL での縮小。使えなければ null。
  function createWebgl(MB, width, height, rotation) {
    if (!window.OffscreenCanvas) return null;
    var canvas = new OffscreenCanvas(width, height);
    var gl = canvas.getContext('webgl', { alpha: false, antialias: false, depth: false });
    if (!gl) return null;

    var program = gl.createProgram();
    [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, FRAGMENT]].forEach(function (item) {
      var shader = gl.createShader(item[0]);
      gl.shaderSource(shader, item[1]);
      gl.compileShader(shader);
      gl.attachShader(program, shader);
    });
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) return null;
    gl.useProgram(program);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    var position = gl.getAttribLocation(program, 'p');
    gl.enableVertexAttribArray(position);
    gl.vertexAttribPointer(position, 2, gl.FLOAT, false, 0, 0);
    gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    var quarter = Math.round(rotation / 90) % 4;
    var cos = [1, 0, -1, 0][quarter];
    var sin = [0, -1, 0, 1][quarter];
    gl.uniformMatrix2fv(gl.getUniformLocation(program, 'turn'), false, [cos, sin, -sin, cos]);
    gl.uniform2f(gl.getUniformLocation(program, 'tap'), 0.5 / width, 0.5 / height);
    gl.viewport(0, 0, width, height);

    return {
      // 縮小したコマ。端末が WebGL を取り上げていたら null(真っ黒なコマを出さない)。
      draw: function (sample) {
        var frame = sample.toVideoFrame();
        try {
          gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGB, gl.RGB, gl.UNSIGNED_BYTE, frame);
        } finally {
          frame.close();
        }
        gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
        var result = new MB.VideoSample(canvas, { timestamp: sample.timestamp, duration: sample.duration });
        if (!gl.isContextLost()) return result;
        result.close();
        return null;
      },
      failed: function () { return gl.getError() !== gl.NO_ERROR; },
      release: function () {
        var extension = gl.getExtension('WEBGL_lose_context');
        if (extension) extension.loseContext();
      }
    };
  }

  function createComparer() {
    var canvas = new OffscreenCanvas(COMPARE_SIZE, COMPARE_SIZE);
    var context = canvas.getContext('2d', { willReadFrequently: true });

    function pixels(sample) {
      var frame = sample.toVideoFrame();
      context.drawImage(frame, 0, 0, COMPARE_SIZE, COMPARE_SIZE);
      frame.close();
      return context.getImageData(0, 0, COMPARE_SIZE, COMPARE_SIZE).data;
    }

    // 同じなら true、違えば false、このコマでは見比べられなければ null。
    return function (expected, actual) {
      var before = pixels(expected);
      var after = pixels(actual);
      var difference = 0;
      var lowest = [255, 255, 255];
      var highest = [0, 0, 0];
      for (var i = 0; i < before.length; i += 4) {
        for (var j = 0; j < 3; j += 1) {
          difference += Math.abs(before[i + j] - after[i + j]);
          lowest[j] = Math.min(lowest[j], before[i + j]);
          highest[j] = Math.max(highest[j], before[i + j]);
        }
      }
      if (difference / (COMPARE_SIZE * COMPARE_SIZE * 3) > MAX_DIFFERENCE) return false;
      return highest.some(function (value, channel) { return value - lowest[channel] >= MIN_CONTRAST; }) ? true : null;
    };
  }

  function start(MB, options) {
    var frameRate = options.frameRate;
    var mode = 'compare'; // compare(見比べ) → tryCanvas → tryWebgl(速さを測る) → webgl / canvas(決定)
    var webgl = null;
    var compare = null;
    var count = 0;
    var trialStartedAt = 0;
    var canvasTime = 0;
    var bypass = false;
    var released = false;
    var last = null; // 直前に縮小したコマ(間引くときだけ)
    var lastSlot = null;

    function useCanvas() {
      mode = 'canvas';
      if (webgl) webgl.release();
      webgl = null;
    }

    // ライブラリの標準の処理(2D canvas)。
    function drawCanvas(sample, description) {
      bypass = true;
      try {
        // 差し込み口を通るのは、呼び出してから最初の中断までの間だけ。
        return sample.transform({ width: description.width, height: description.height, fit: description.fit, alpha: description.alpha });
      } finally {
        bypass = false;
      }
    }

    function drawWebgl(sample) {
      var result = null;
      try { result = webgl.draw(sample); } catch (error) { /* この端末・動画では使えない */ }
      if (!result) useCanvas();
      return result;
    }

    // 測り終えたら、かかった時間を返す。
    function measure() {
      count += 1;
      if (count === TRIAL_SKIP) trialStartedAt = performance.now();
      return count === TRIAL_SKIP + TRIAL_FRAMES ? performance.now() - trialStartedAt : null;
    }

    function enter(next) { mode = next; count = 0; }

    async function compareFrame(sample, description) {
      var expected = await drawCanvas(sample, description);
      if (released || count++ % COMPARE_EVERY !== 0) return expected;
      try {
        if (!webgl && !description.flip) webgl = createWebgl(MB, description.width, description.height, description.rotation);
        compare = compare || createComparer();
        var actual = webgl && drawWebgl(sample);
        var same = actual ? !webgl.failed() && compare(expected, actual) : false;
        if (actual) actual.close();
        if (same) enter('tryCanvas');
        else if (same === false) useCanvas();
      } catch (error) {
        useCanvas();
      }
      return expected;
    }

    async function resize(sample, description) {
      if (mode === 'compare') return compareFrame(sample, description);
      if (mode === 'tryCanvas') {
        canvasTime = measure();
        if (canvasTime !== null) enter('tryWebgl');
      } else if (mode === 'tryWebgl') {
        var webglTime = measure();
        if (webglTime !== null) {
          if (webglTime < canvasTime * REQUIRED_GAIN) mode = 'webgl'; else useCanvas();
        }
      }
      var result = mode === 'webgl' || mode === 'tryWebgl' ? drawWebgl(sample) : null;
      return result || drawCanvas(sample, description);
    }

    var resizer = {
      transform: function (sample, description) {
        if (bypass || released) return null;
        return (async function () {
          // コマの区切り方はライブラリの間引きと同じ式(同じ区切りの2コマ目からは捨てられる)。
          var slot = frameRate ? Math.floor(sample.timestamp * frameRate) : null;
          if (last && slot <= lastSlot) {
            var repeated = last.clone();
            repeated.setTimestamp(sample.timestamp);
            repeated.setDuration(sample.duration);
            return repeated;
          }
          var result = await resize(sample, description);
          if (frameRate && !released) {
            if (last) last.close();
            last = result.clone();
            lastSlot = slot;
          }
          return result;
        })();
      },
      method: function () { return mode === 'webgl' ? 'webgl' : 'canvas'; },
      release: function () {
        released = true;
        if (active === resizer) active = null;
        if (last) last.close();
        last = null;
        if (webgl) webgl.release();
        webgl = null;
      }
    };
    install(MB);
    active = resizer;
    return resizer;
  }

  window.BusinessVideoFrameResizer = { start: start };
})();
