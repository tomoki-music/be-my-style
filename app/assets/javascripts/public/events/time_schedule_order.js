// タイムスケジュール作成の「出演順を編集」(app/views/public/event_time_schedules/_order_editor.html.haml)。
// 「上へ」「下へ」「○番目へ」とハンドルのドラッグで一覧の行を動かし、番号・移動先の選択肢・「この順番で再計算」の値を揃えるだけ。
// どの操作も moveTo を通すので、画面の並びと送信する順番(「この順番で再計算」の値と設定フォームの schedule[order])は常に一致する。
// 再計算と順番の検証はサーバー側で行う。
(function () {
  var EDITOR = '[data-order-editor]';

  function items(editor) {
    return Array.prototype.slice.call(editor.querySelectorAll('[data-order-list] > [data-token]'));
  }

  function refresh(editor) {
    var list = items(editor);
    list.forEach(function (item, index) {
      item.querySelector('.time-schedule__order-number').textContent = index + 1;
      item.querySelector('[data-order-move="up"]').disabled = index === 0;
      item.querySelector('[data-order-move="down"]').disabled = index === list.length - 1;
      item.querySelector('[data-order-jump]').value = String(index + 1);
    });
    var tokens = list.map(function (item) { return item.dataset.token; }).join(',');
    var apply = editor.querySelector('[data-order-apply]');
    if (apply) apply.value = tokens;
    syncForm(editor, tokens);
  }

  // 設定フォームの schedule[order] を一覧に合わせる。「設定を変えて再計算」など、どのボタンで送っても編集中の順番が入る。
  // 一覧が表示時の順番に戻ったら表示時の状態(おまかせ順なら schedule[order] なし)に戻し、おまかせ順を保つ。
  function syncForm(editor, tokens) {
    var form = document.getElementById('time-schedule-form');
    if (!form) return;
    var value = tokens === editor.dataset.orderInitial ? editor.dataset.orderApplied : tokens;
    var input = form.querySelector('#schedule_order');
    if (!value) {
      if (input) input.parentNode.removeChild(input);
      return;
    }
    if (!input) {
      input = document.createElement('input');
      input.type = 'hidden';
      input.name = 'schedule[order]';
      input.id = 'schedule_order';
      form.insertBefore(input, form.firstChild);
    }
    input.value = value;
  }

  function moveTo(editor, item, position) {
    var listEl = editor.querySelector('[data-order-list]');
    var others = items(editor).filter(function (other) { return other !== item; });
    var index = Math.max(0, Math.min(position, others.length));
    listEl.insertBefore(item, others[index] || null);
    refresh(editor);
    var status = editor.querySelector('[data-order-status]');
    if (status) status.textContent = item.dataset.title + 'を' + (index + 1) + '番目に移動しました。「この順番で再計算」で進行表に反映します。';
  }

  document.addEventListener('click', function (event) {
    var button = event.target.closest && event.target.closest('[data-order-move]');
    if (!button) return;
    var editor = button.closest(EDITOR);
    if (!editor) return;
    event.preventDefault();
    var item = button.closest('li');
    var index = items(editor).indexOf(item);
    var up = button.dataset.orderMove === 'up';
    moveTo(editor, item, up ? index - 1 : index + 1);
    // 端まで動かしてボタンが押せなくなったら、反対側のボタンにフォーカスを移す。
    var focusTarget = button.disabled ? item.querySelector('[data-order-move="' + (up ? 'down' : 'up') + '"]') : button;
    if (focusTarget && !focusTarget.disabled) focusTarget.focus();
  });

  document.addEventListener('change', function (event) {
    var select = event.target.closest && event.target.closest('[data-order-jump]');
    if (!select) return;
    var editor = select.closest(EDITOR);
    if (!editor) return;
    var item = select.closest('li');
    moveTo(editor, item, parseInt(select.value, 10) - 1);
    select.focus();
  });
  // ---- ドラッグ(マウス・タッチ共通の Pointer Events) ----
  // ハンドル(touch-action: none)からだけ始めるので、曲名などに触れた指は通常の縦スクロールになる。
  // ドラッグ中の行は position: fixed で指に付いていき、一覧には「ここに入る」枠だけを動かす。
  // 行そのものは離すまで元の位置にあるため、キャンセル時は枠を消すだけで開始前の順番に戻る。
  var MAX_SPEED = 18; // 1フレームあたりの最大スクロール量(px)

  // 画面の上下端からこの距離に入ったら自動スクロールする。PCは固定ヘッダーが上に重なるので画面の高さに比例させる。
  function edge() {
    return Math.max(64, Math.min(140, window.innerHeight * 0.15));
  }
  var drag = null;

  function others(editor, item) {
    return items(editor).filter(function (other) { return other !== item; });
  }

  function placePlaceholder() {
    var rest = others(drag.editor, drag.item);
    var before = null;
    for (var i = 0; i < rest.length; i++) {
      var rect = rest[i].getBoundingClientRect();
      if (drag.y < rect.top + rect.height / 2) { before = rest[i]; break; }
    }
    if (drag.placeholder.nextElementSibling !== before) drag.list.insertBefore(drag.placeholder, before);
    var position = rest.indexOf(before);
    drag.position = position === -1 ? rest.length : position;
    drag.label.textContent = 'ここに入る（' + (drag.position + 1) + '番目）';
    drag.item.querySelector('.time-schedule__order-number').textContent = drag.position + 1;
  }

  function follow() {
    drag.item.style.top = (drag.y - drag.offsetY) + 'px';
  }

  function autoScroll() {
    if (!drag) return;
    var speed = 0;
    var size = edge();
    if (drag.y < size) speed = -Math.ceil(MAX_SPEED * (size - drag.y) / size);
    else if (drag.y > window.innerHeight - size) speed = Math.ceil(MAX_SPEED * (drag.y - (window.innerHeight - size)) / size);
    if (speed !== 0) {
      var before = window.pageYOffset;
      window.scrollBy(0, speed);
      if (window.pageYOffset !== before) placePlaceholder();
    }
    drag.frame = window.requestAnimationFrame(autoScroll);
  }

  function finish(commit) {
    var current = drag;
    drag = null;
    window.cancelAnimationFrame(current.frame);
    document.removeEventListener('keydown', onKeydown, true);
    current.item.classList.remove('time-schedule__order-item--dragging');
    current.item.removeAttribute('style');
    current.editor.classList.remove('time-schedule__order--dragging');
    current.placeholder.parentNode.removeChild(current.placeholder);
    var status = current.editor.querySelector('[data-order-status]');
    if (commit && current.position !== current.startIndex) {
      moveTo(current.editor, current.item, current.position);
      return;
    }
    refresh(current.editor); // ドラッグ中に書き換えた番号を元に戻す
    if (status) status.textContent = current.item.dataset.title + 'の移動を取り消しました。順番は変わっていません。';
  }

  function onKeydown(event) {
    if (drag && event.key === 'Escape') {
      event.preventDefault();
      finish(false);
    }
  }

  document.addEventListener('pointerdown', function (event) {
    var handle = event.target.closest && event.target.closest('[data-order-handle]');
    if (!handle || drag) return;
    if (event.pointerType === 'mouse' && event.button !== 0) return;
    var editor = handle.closest(EDITOR);
    var item = handle.closest('li');
    if (!editor || !item) return;
    event.preventDefault();

    var rect = item.getBoundingClientRect();
    var placeholder = document.createElement('li');
    placeholder.className = 'time-schedule__order-placeholder';
    placeholder.setAttribute('aria-hidden', 'true');
    placeholder.style.height = rect.height + 'px';
    var label = document.createElement('span');
    placeholder.appendChild(label);

    drag = {
      editor: editor, item: item, handle: handle, list: item.parentNode, placeholder: placeholder, label: label,
      pointerId: event.pointerId, offsetY: event.clientY - rect.top, y: event.clientY,
      startIndex: items(editor).indexOf(item), position: items(editor).indexOf(item), frame: null
    };
    item.parentNode.insertBefore(placeholder, item.nextSibling);
    item.classList.add('time-schedule__order-item--dragging');
    item.style.left = rect.left + 'px';
    item.style.width = rect.width + 'px';
    editor.classList.add('time-schedule__order--dragging');
    follow();
    placePlaceholder();
    if (handle.setPointerCapture) {
      try { handle.setPointerCapture(event.pointerId); } catch (e) { /* 合成イベントなどで捕捉できなくても続行する */ }
    }
    document.addEventListener('keydown', onKeydown, true);
    drag.frame = window.requestAnimationFrame(autoScroll);
  });

  document.addEventListener('pointermove', function (event) {
    if (!drag || event.pointerId !== drag.pointerId) return;
    event.preventDefault();
    drag.y = event.clientY;
    follow();
    placePlaceholder();
  });

  document.addEventListener('pointerup', function (event) {
    if (!drag || event.pointerId !== drag.pointerId) return;
    drag.y = event.clientY;
    placePlaceholder();
    finish(true);
  });

  // 着信・通知・OSのジェスチャーなどで操作が途切れたら、開始前の順番のまま終える。
  document.addEventListener('pointercancel', function (event) {
    if (drag && event.pointerId === drag.pointerId) finish(false);
  });

  // ハンドルの長押しでiPhoneのメニューや文字選択が出ないようにする。
  document.addEventListener('contextmenu', function (event) {
    if (drag || (event.target.closest && event.target.closest('[data-order-handle]'))) event.preventDefault();
  });

  // Turbolinks でページを離れるときに途中のドラッグを残さない。
  document.addEventListener('turbolinks:before-cache', function () {
    if (drag) finish(false);
  });
})();
