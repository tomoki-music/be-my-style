// タイムスケジュール作成の「出演順・メンバー」一覧(app/views/public/event_time_schedules/_order_editor.html.haml)。
// 一覧には出演枠の行(data-order-row="slot")と休憩の行(data-order-row="break")が進行表の順に並び、その間に転換・要確認の行
// (data-static-before="すぐ後の出演枠のトークン")がある。並べ替えは一覧の行を動かし(曲名・演奏回・担当者は行ごと一緒に動く)、
// 番号・移動先の選択肢・「この順番で再計算」の値・設定フォームの schedule[order] / schedule[breaks] を揃えるだけ。
// 時刻・転換・要確認の確定と、順番・休憩の位置の検証はサーバー側の再計算で行う。表示時から並びが変わっている間は
// 一覧に「再計算で確定」の印(--edited)を付け、古い時刻・転換・要確認の行を隠す。
//
// - 出演枠の並べ替え(「上へ」「下へ」「○番目へ」・ドラッグ)はどれも layoutSlots で並べ直す。手で動かした休憩は直前の出演枠に
//   ついていき(その枠のすぐ後に置き、ほかの枠を間に入れない)、動かしていない休憩は「○番目の後」の位置に残す。
//   2回演奏の曲は1回目・2回目が別の出演枠(別トークン)なので、休憩はどちらか一方についていく。
// - 休憩の行は出演枠と出演枠の間にだけ動かせる(先頭・最後・休憩の隣には置けない)。動かした休憩は data-break-manual="1"
//   になり、直前の出演枠のトークンで送る。動かしていない休憩は「*」(おまかせ位置)として送る。
// - 出演枠を動かした結果、指定した休憩が置けない位置に来たら、その行と一覧の下に知らせる(送るとサーバーが置き直す)。
(function () {
  var EDITOR = '[data-order-editor]';
  var CIRCLED = '①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳';

  function rows(editor) {
    return Array.prototype.slice.call(editor.querySelectorAll('[data-order-list] > [data-order-row]'));
  }

  function isBreak(row) {
    return row.dataset.orderRow === 'break';
  }

  function slots(editor) {
    return rows(editor).filter(function (row) { return !isBreak(row); });
  }

  function breaks(editor) {
    return rows(editor).filter(isBreak);
  }

  function signature(editor) {
    return rows(editor).map(function (row) {
      return isBreak(row) ? 'B' + row.dataset.breakManual : row.dataset.token;
    }).join(',');
  }

  // 動かす前の並び。送る値を表示時の状態に戻すかどうかの比較に使う。
  function ensureInit(editor) {
    if (editor.dataset.orderSignature === undefined) editor.dataset.orderSignature = signature(editor);
  }

  function breakMinutes(editor) {
    var input = document.getElementById('schedule_break_minutes');
    var value = input ? parseInt(input.value, 10) : NaN;
    return isNaN(value) ? editor.dataset.breakMinutes : String(value);
  }

  // 休憩の直前の出演枠(無ければ null)と、置けない理由(置ける位置なら null)。
  function breakPlace(list, index) {
    var previous = list[index - 1];
    var next = list[index + 1];
    var anchor = null;
    for (var i = index - 1; i >= 0; i--) {
      if (!isBreak(list[i])) { anchor = list[i]; break; }
    }
    var problem = null;
    if (!previous) problem = '先頭には置けません';
    else if (isBreak(previous)) problem = '休憩が続いています';
    else if (!next) problem = '最後の出演枠の後には置けません';
    return { anchor: anchor, problem: problem };
  }

  // 休憩 item を置ける位置(直前の出演枠)。最後の出演枠の後と、ほかの休憩がすでにある区切りは除く。
  function validAnchors(editor, item) {
    var list = rows(editor).filter(function (row) { return row !== item; });
    var slotList = list.filter(function (row) { return !isBreak(row); });
    return slotList.filter(function (slot, index) {
      if (index === slotList.length - 1) return false;
      var next = list[list.indexOf(slot) + 1];
      return next && !isBreak(next);
    });
  }

  // 「6番目の後（曲名）」。選択肢が狭い画面で切れても、先頭で位置が分かるようにする。
  function boundaryLabel(slotList, slot) {
    return (slotList.indexOf(slot) + 1) + '番目の後（' + slot.dataset.title + '）';
  }

  function refreshBreaks(editor) {
    var list = rows(editor);
    var slotList = slots(editor);
    var minutes = breakMinutes(editor);
    var invalid = 0;
    var number = 0;
    list.forEach(function (row, index) {
      if (!isBreak(row)) return;
      number += 1;
      var title = '休憩' + (CIRCLED.charAt(number - 1) || number) + (minutes ? '（' + minutes + '分）' : '');
      row.querySelector('[data-break-title]').textContent = title;
      var minutesCell = row.querySelector('[data-break-minutes-cell]');
      if (minutesCell && minutes) minutesCell.textContent = minutes;
      row.dataset.title = title;
      var place = breakPlace(list, index);
      var manual = row.dataset.breakManual === '1';
      var message = row.querySelector('[data-break-invalid]');
      var showProblem = manual && place.problem;
      if (showProblem) invalid += 1;
      message.hidden = !showProblem;
      message.textContent = showProblem ? place.problem + '。出演枠と出演枠の間に動かしてください。' : '';
      row.classList.toggle('time-schedule__order-item--invalid', !!showProblem);

      var anchors = validAnchors(editor, row);
      var currentIndex = place.anchor ? slotList.indexOf(place.anchor) : -1;
      var up = anchors.filter(function (slot) { return slotList.indexOf(slot) < currentIndex; });
      var down = anchors.filter(function (slot) { return slotList.indexOf(slot) > currentIndex || (place.problem && currentIndex === -1); });
      var upButton = row.querySelector('[data-order-move="up"]');
      var downButton = row.querySelector('[data-order-move="down"]');
      upButton.disabled = up.length === 0;
      downButton.disabled = down.length === 0;
      upButton.setAttribute('aria-label', title + 'を上へ');
      downButton.setAttribute('aria-label', title + 'を下へ');

      var select = row.querySelector('[data-break-jump]');
      select.setAttribute('aria-label', title + 'の移動先');
      select.innerHTML = '';
      if (place.problem) {
        var placeholder = document.createElement('option');
        placeholder.value = '';
        placeholder.textContent = '置けない位置にあります';
        placeholder.disabled = true;
        placeholder.selected = true;
        select.appendChild(placeholder);
      }
      anchors.forEach(function (slot) {
        var option = document.createElement('option');
        option.value = slot.dataset.token;
        option.textContent = boundaryLabel(slotList, slot).replace('の後', 'の後へ');
        option.selected = !place.problem && slot === place.anchor;
        select.appendChild(option);
      });
      // 今の位置が「休憩の隣」などで候補から外れていても、置ける位置なら選択肢に残す。
      if (!place.problem && anchors.indexOf(place.anchor) === -1 && place.anchor) {
        var current = document.createElement('option');
        current.value = place.anchor.dataset.token;
        current.textContent = boundaryLabel(slotList, place.anchor);
        current.selected = true;
        select.insertBefore(current, select.firstChild);
      }
    });
    var warning = editor.querySelector('[data-break-warning]');
    if (warning) {
      warning.hidden = invalid === 0;
      warning.textContent = invalid === 0 ? '' : '置けない位置にある休憩が' + invalid + '件あります。このまま再計算すると、その休憩はおまかせ位置に置き直します。';
    }
  }

  function refresh(editor) {
    var slotList = slots(editor);
    slotList.forEach(function (item, index) {
      item.querySelector('.time-schedule__order-number').textContent = index + 1;
      item.querySelector('[data-order-move="up"]').disabled = index === 0;
      item.querySelector('[data-order-move="down"]').disabled = index === slotList.length - 1;
      item.querySelector('[data-order-jump]').value = String(index + 1);
    });
    refreshBreaks(editor);
    var tokens = slotList.map(function (item) { return item.dataset.token; }).join(',');
    var unchanged = tokens === editor.dataset.orderInitial;
    var apply = editor.querySelector('[data-order-apply]');
    // おまかせ順のまま休憩だけ動かした場合は、出演順を「主催者が指定した順番」にしない。
    if (apply) apply.value = unchanged && !editor.dataset.orderApplied ? '' : tokens;
    syncForm(editor, 'schedule[order]', 'schedule_order', unchanged ? editor.dataset.orderApplied : tokens);
    var edited = signature(editor) !== editor.dataset.orderSignature;
    var breakValue = edited ? breaksValue(editor) : editor.dataset.breaksApplied;
    syncForm(editor, 'schedule[breaks]', 'schedule_breaks', breakValue);
    markEdited(editor, edited);
  }

  // 並べ替え中の印。時刻は移動前の順番で計算したものなので隠し、Excelのボタンにも未反映と出す。
  function markEdited(editor, edited) {
    editor.classList.toggle('time-schedule__lineup--edited', edited);
    var note = editor.querySelector('[data-lineup-edited]');
    if (note) note.hidden = !edited;
    Array.prototype.forEach.call(document.querySelectorAll('[data-lineup-download-stale]'), function (element) {
      element.hidden = !edited;
    });
  }

  // 休憩を進行表の順に。動かした休憩は直前の出演枠(先頭なら「-」)、動かしていない休憩は「*」。どれも動かしていなければ空。
  function breaksValue(editor) {
    var list = rows(editor);
    var manual = false;
    var tokens = [];
    list.forEach(function (row, index) {
      if (!isBreak(row)) return;
      if (row.dataset.breakManual !== '1') {
        tokens.push('*');
        return;
      }
      manual = true;
      var anchor = breakPlace(list, index).anchor;
      tokens.push(anchor ? anchor.dataset.token : '-');
    });
    return manual ? tokens.join(',') : '';
  }

  // 設定フォームの hidden を一覧に合わせる。「設定を変えて再計算」など、どのボタンで送っても編集中の内容が入る。
  // 値が空なら hidden を消す(おまかせ順・おまかせ位置のまま)。
  function syncForm(editor, name, id, value) {
    var form = document.getElementById('time-schedule-form');
    if (!form) return;
    var input = form.querySelector('#' + id);
    if (!value) {
      if (input) input.parentNode.removeChild(input);
      return;
    }
    if (!input) {
      input = document.createElement('input');
      input.type = 'hidden';
      input.name = name;
      input.id = id;
      form.insertBefore(input, form.firstChild);
    }
    input.value = value;
  }

  function announce(editor, text) {
    var status = editor.querySelector('[data-order-status]');
    if (status) status.textContent = text;
  }

  // 出演枠を order の順に並べ直す(転換・要確認の行はすぐ後の出演枠の前に付けて一緒に動かす)。手で動かした休憩は直前の出演枠のすぐ後へ(その枠が最後になれば最後の後に置き、
  // 置けない位置として知らせる)。動かしていない休憩と、先頭にあって直前の枠が無い休憩は「○番目の後」の位置に残す。
  // 同じ区切りでは、手で動かした休憩を先に置く(ついていく枠との間に何も入れない)。
  function layoutSlots(editor, order) {
    var pinned = {};
    var loose = {};
    var count = 0;
    var previous = null;
    rows(editor).forEach(function (row) {
      if (!isBreak(row)) {
        count += 1;
        previous = row;
      } else if (row.dataset.breakManual === '1' && previous) {
        (pinned[previous.dataset.token] = pinned[previous.dataset.token] || []).push(row);
      } else {
        (loose[count] = loose[count] || []).push(row);
      }
    });
    var listEl = editor.querySelector('[data-order-list]');
    var statics = {};
    Array.prototype.forEach.call(listEl.querySelectorAll(':scope > [data-static-before]'), function (row) {
      (statics[row.dataset.staticBefore] = statics[row.dataset.staticBefore] || []).push(row);
    });
    (loose[0] || []).forEach(function (row) { listEl.appendChild(row); });
    order.forEach(function (slot, slotIndex) {
      (statics[slot.dataset.token] || []).forEach(function (row) { listEl.appendChild(row); });
      listEl.appendChild(slot);
      (pinned[slot.dataset.token] || []).forEach(function (row) { listEl.appendChild(row); });
      (loose[slotIndex + 1] || []).forEach(function (row) { listEl.appendChild(row); });
    });
    refresh(editor);
  }

  // 出演枠を position 番目(0始まり)の出演枠にする。
  function moveSlotTo(editor, item, position) {
    ensureInit(editor);
    var order = slots(editor).filter(function (slot) { return slot !== item; });
    var index = Math.max(0, Math.min(position, order.length));
    order.splice(index, 0, item);
    layoutSlots(editor, order);
    announce(editor, item.dataset.title + 'を' + (index + 1) + '番目に移動しました。「この順番で再計算」で進行表に反映します。');
  }

  // 休憩を、出演枠 anchor の直後に置く。
  function moveBreakTo(editor, item, anchor) {
    ensureInit(editor);
    anchor.parentNode.insertBefore(item, anchor.nextSibling);
    markManual(item);
    refresh(editor);
    announce(editor, item.dataset.title + 'を' + boundaryLabel(slots(editor), anchor) + 'に移動しました。「この順番で再計算」で進行表に反映します。');
  }

  function markManual(item) {
    item.dataset.breakManual = '1';
    var detail = item.querySelector('[data-break-detail]');
    if (detail) detail.textContent = '主催者が指定した位置（「この順番で再計算」で反映します）';
  }

  function moveBreakStep(editor, item, up) {
    var list = rows(editor);
    var slotList = slots(editor);
    var place = breakPlace(list, list.indexOf(item));
    var currentIndex = place.anchor ? slotList.indexOf(place.anchor) : -1;
    var anchors = validAnchors(editor, item);
    var target = up
      ? anchors.filter(function (slot) { return slotList.indexOf(slot) < currentIndex; }).pop()
      : anchors.filter(function (slot) { return slotList.indexOf(slot) > currentIndex || (place.problem && currentIndex === -1); })[0];
    if (target) moveBreakTo(editor, item, target);
  }

  document.addEventListener('click', function (event) {
    var button = event.target.closest && event.target.closest('[data-order-move]');
    if (!button) return;
    var editor = button.closest(EDITOR);
    if (!editor) return;
    event.preventDefault();
    var item = button.closest('li');
    var up = button.dataset.orderMove === 'up';
    if (isBreak(item)) {
      moveBreakStep(editor, item, up);
    } else {
      var index = slots(editor).indexOf(item);
      moveSlotTo(editor, item, up ? index - 1 : index + 1);
    }
    // 端まで動かしてボタンが押せなくなったら、反対側のボタンにフォーカスを移す。
    var focusTarget = button.disabled ? item.querySelector('[data-order-move="' + (up ? 'down' : 'up') + '"]') : button;
    if (focusTarget && !focusTarget.disabled) focusTarget.focus();
  });

  document.addEventListener('change', function (event) {
    var select = event.target.closest && event.target.closest('[data-order-jump], [data-break-jump]');
    if (!select) return;
    var editor = select.closest(EDITOR);
    if (!editor) return;
    var item = select.closest('li');
    if (select.hasAttribute('data-break-jump')) {
      var anchor = slots(editor).filter(function (slot) { return slot.dataset.token === select.value; })[0];
      if (anchor) moveBreakTo(editor, item, anchor);
      item.querySelector('[data-break-jump]').focus();
    } else {
      moveSlotTo(editor, item, parseInt(select.value, 10) - 1);
      select.focus();
    }
  });

  // 休憩1回の時間を書き換えたら、一覧の「休憩①（10分）」も合わせる。
  document.addEventListener('input', function (event) {
    if (!event.target || event.target.id !== 'schedule_break_minutes') return;
    Array.prototype.forEach.call(document.querySelectorAll(EDITOR), refreshBreaks);
  });

  // ---- ドラッグ(マウス・タッチ共通の Pointer Events) ----
  // ハンドル(touch-action: none)からだけ始めるので、曲名などに触れた指は通常の縦スクロールになる。
  // ドラッグ中の行は position: fixed で指に付いていき、一覧には「ここに入る」枠だけを動かす。
  // 行そのものは離すまで元の位置にあるため、キャンセル時は枠を消すだけで開始前の順番に戻る。
  // 休憩の行は出演枠と出演枠の間でだけ離せる(それ以外の位置では「ここには置けません」と出し、離しても動かさない)。
  var MAX_SPEED = 18; // 1フレームあたりの最大スクロール量(px)

  // 画面の上下端からこの距離に入ったら自動スクロールする。PCは固定ヘッダーが上に重なるので画面の高さに比例させる。
  function edge() {
    return Math.max(64, Math.min(140, window.innerHeight * 0.15));
  }
  var drag = null;

  function others(editor, item) {
    return rows(editor).filter(function (other) { return other !== item; });
  }

  // 休憩を rest の position 番目の前に入れたときの直前の出演枠(置けない位置なら null)。
  function breakDropAnchor(rest, position) {
    var previous = rest[position - 1];
    var next = rest[position];
    if (!previous || !next || isBreak(previous) || isBreak(next)) return null;
    return previous;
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
    if (drag.isBreak) {
      drag.anchor = breakDropAnchor(rest, drag.position);
      var slotList = rest.filter(function (row) { return !isBreak(row); });
      drag.label.textContent = drag.anchor ? 'ここに入る（' + boundaryLabel(slotList, drag.anchor) + '）' : 'ここには置けません（出演枠と出演枠の間に動かしてください）';
      drag.placeholder.classList.toggle('time-schedule__order-placeholder--invalid', !drag.anchor);
    } else {
      var slotNumber = rest.slice(0, drag.position).filter(function (row) { return !isBreak(row); }).length + 1;
      drag.label.textContent = 'ここに入る（' + slotNumber + '番目）';
      drag.item.querySelector('.time-schedule__order-number').textContent = slotNumber;
    }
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
    var rest = others(current.editor, current.item);
    current.placeholder.parentNode.removeChild(current.placeholder);
    var moved = current.position !== current.startIndex;
    if (commit && moved && current.isBreak && current.anchor) {
      moveBreakTo(current.editor, current.item, current.anchor);
      return;
    }
    if (commit && moved && !current.isBreak) {
      // 「ここに入る」枠より前にある出演枠の数で何番目かを決め、ボタン操作と同じ並べ直しをする。
      moveSlotTo(current.editor, current.item, rest.slice(0, current.position).filter(function (row) { return !isBreak(row); }).length);
      return;
    }
    refresh(current.editor); // ドラッグ中に書き換えた番号を元に戻す
    var reason = commit && moved && current.isBreak ? '休憩は出演枠と出演枠の間にだけ置けます。' : '';
    announce(current.editor, reason + current.item.dataset.title + 'の移動を取り消しました。順番は変わっていません。');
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
    ensureInit(editor);

    var rect = item.getBoundingClientRect();
    var placeholder = document.createElement('li');
    placeholder.className = 'time-schedule__order-placeholder';
    placeholder.setAttribute('aria-hidden', 'true');
    placeholder.style.height = rect.height + 'px';
    var label = document.createElement('span');
    placeholder.appendChild(label);

    var startIndex = others(editor, item).indexOf(item.nextElementSibling);
    drag = {
      editor: editor, item: item, handle: handle, list: item.parentNode, placeholder: placeholder, label: label,
      isBreak: isBreak(item), anchor: null,
      pointerId: event.pointerId, offsetY: event.clientY - rect.top, y: event.clientY,
      startIndex: startIndex === -1 ? others(editor, item).length : startIndex, position: null, frame: null
    };
    drag.position = drag.startIndex;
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

  // 休憩の行の移動先(「○番目の後」)は一覧から作る。
  function setup() {
    Array.prototype.forEach.call(document.querySelectorAll(EDITOR), function (editor) {
      ensureInit(editor);
      refreshBreaks(editor);
    });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', setup);
  else setup();
  document.addEventListener('turbolinks:load', setup);
})();
