// タイムスケジュール作成の「出演順・メンバー」一覧(app/views/public/event_time_schedules/_order_editor.html.haml)を、
// 編集するたびに今の内容で描き直す。
//
// - 候補のチェック・ラジオ(_lineup_picker)、「交代で2回演奏にする／1回演奏に戻す」、並べ替え(time_schedule_order.js が
//   出す time-schedule:order-changed)、設定フォームの値の変更のどれでも、設定フォーム(#time-schedule-form。一覧の入力も
//   form 属性で属している)の今の値を lineup アクションに送り、返ってきた一覧に置き換える。時刻・転換・休憩・担当・
//   出演曲数は再計算と同じ処理で作られるので、編集中の「予定時刻」は再計算後の時刻・Excelと同じになる。
// - 表示時(最後に再計算した内容)からフォームの値が変わっている間は、見出しに「予定時刻」、下に「この内容で再計算」を出し、
//   Excelのボタンに未反映と出す。
// - 置き換えても、操作していた行(無ければ画面に見えている先頭の行)を画面の同じ高さに残し、フォーカスも戻す
//   (候補を選んだ直後にページが動かないように)。続けて操作した場合は最後の操作の結果だけを使う
//   (先に送った分の応答が後から届いても捨てる。「この内容で再計算」はフォームの今の値を送るので、応答を待つ必要はない)。
// - 描き直せなかったとき(通信・サーバーのエラー)は、選択と並びはそのまま残し、時刻が編集前のままだと見出しと
//   画面下の固定欄に出す(古い時刻を予定・確定として見せない)。次の編集か「この内容で再計算」でやり直せる。
(function () {
  var EDITOR = '[data-order-editor]';
  var ROW = '[data-order-row]';
  var DELAY = 120;
  var state = { seq: 0, timer: null, controller: null, anchor: null };

  function form() {
    return document.getElementById('time-schedule-form');
  }

  function editor() {
    return document.querySelector(EDITOR);
  }

  // フォームの今の値(送る順のまま)。
  function query() {
    var element = form();
    if (!element) return '';
    var params = new URLSearchParams();
    new FormData(element).forEach(function (value, key) {
      if (typeof value === 'string') params.append(key, value);
    });
    return params.toString();
  }

  // 比べる用(同じ名前の値の順番の違いは無視する)。
  function canonical(text) {
    return text.split('&').sort().join('&');
  }

  function markEdited() {
    var element = form();
    var current = editor();
    if (!element || !current) return;
    var edited = canonical(query()) !== element.dataset.lineupBaseline;
    var stale = current.classList.contains('time-schedule__lineup--stale');
    current.classList.toggle('time-schedule__lineup--edited', edited);
    var note = current.querySelector('[data-lineup-edited]');
    if (note) note.hidden = !edited || stale;
    Array.prototype.forEach.call(document.querySelectorAll('[data-lineup-download-stale]'), function (node) {
      node.hidden = !edited;
    });
  }

  // 置き換えた後に同じ行を探すための手がかり。2回演奏に切り替えるとトークンが変わる(s12 → s12-1)ので曲IDも持つ。
  function rowKey(row) {
    if (!row) return null;
    return { token: row.dataset.token || null, song: row.dataset.song || null, index: rows(row.closest(EDITOR)).indexOf(row) };
  }

  function rows(root) {
    return root ? Array.prototype.slice.call(root.querySelectorAll(ROW)) : [];
  }

  function findRow(root, key) {
    if (!key) return null;
    var list = rows(root);
    var found = key.token && list.filter(function (row) { return row.dataset.token === key.token; })[0];
    if (!found && key.song) found = list.filter(function (row) { return row.dataset.song === key.song; })[0];
    if (!found && key.index >= 0) found = list[Math.min(key.index, list.length - 1)];
    return found || null;
  }

  function firstVisibleRow(root) {
    return rows(root).filter(function (row) { return row.getBoundingClientRect().bottom > 0; })[0] || null;
  }

  function describeFocus(root) {
    var active = document.activeElement;
    if (!active || !root.contains(active)) return null;
    if (active.id) return { id: active.id };
    var row = active.closest(ROW);
    var selector = ['data-order-move', 'data-order-jump', 'data-break-jump', 'data-lineup-rounds'].filter(function (name) {
      return active.hasAttribute(name);
    })[0];
    if (!row || !selector) return null;
    var value = active.getAttribute(selector);
    return { row: rowKey(row), selector: '[' + selector + (selector === 'data-order-move' ? '="' + value + '"' : '') + ']' };
  }

  function restoreFocus(root, info) {
    if (!info) return;
    var target = info.id ? document.getElementById(info.id) : null;
    if (!target && info.row) {
      var row = findRow(root, info.row);
      target = row && row.querySelector(info.selector);
    }
    if (target && !target.disabled) target.focus({ preventScroll: true });
  }

  function schedule(row) {
    var current = editor();
    if (!current) return;
    state.seq += 1;
    if (row !== undefined) state.anchor = rowKey(row);
    current.classList.add('time-schedule__lineup--loading');
    markEdited();
    window.clearTimeout(state.timer);
    state.timer = window.setTimeout(load, DELAY);
  }

  function load() {
    var current = editor();
    if (!current) return;
    var text = query();
    if (text === current.dataset.lineupRendered) {
      // 表示中の一覧がちょうど今の内容のもの(選び直して元に戻したなど)。描き直せなかった印も外す。
      current.classList.remove('time-schedule__lineup--loading');
      setStale(current, false);
      markEdited();
      return;
    }
    if (state.controller) state.controller.abort();
    var controller = window.AbortController ? new AbortController() : null;
    state.controller = controller;
    var seq = state.seq;
    fetch(current.dataset.lineupUrl + '?' + text, {
      credentials: 'same-origin',
      headers: { Accept: 'text/html', 'X-Requested-With': 'XMLHttpRequest' },
      signal: controller ? controller.signal : undefined
    }).then(function (response) {
      return response.text().then(function (body) { return { ok: response.ok, status: response.status, body: body }; });
    }).then(function (result) {
      if (seq !== state.seq) return; // 送った後にまた操作された(その操作の結果を待つ)
      if (!result.ok) return showError(result.status, result.body);
      // ドラッグ中は置き換えない(離したときに並べ替えの通知が来て、もう一度描き直す)。
      if (document.querySelector('.time-schedule__order--dragging')) return;
      replace(result.body, text);
    }).catch(function (error) {
      if (error && error.name === 'AbortError') return;
      if (seq === state.seq) showError(0, '');
    });
  }

  function showError(status, body) {
    var current = editor();
    if (!current) return;
    current.classList.remove('time-schedule__lineup--loading');
    setStale(current, true);
    markEdited();
    var message = current.querySelector('[data-lineup-error]');
    if (!message) return;
    var reason =
      status === 422 ? '設定の値を確認してください（' + body + '）' :
      status === 409 ? body :
      status ? 'サーバーで計算できませんでした（' + status + '）。時間をおいて操作し直すか、「この内容で再計算」を押してください。' :
      '通信できませんでした。時間をおいて操作し直すか、「この内容で再計算」を押してください。';
    message.textContent = '予定時刻を更新できませんでした。表示中の時刻は編集前のものです。' + reason;
    message.hidden = false;
  }

  // 描き直せなかった印。見出しの「予定時刻」を「時刻は未更新」に替え、エラーの文は描き直せたときに消す。
  function setStale(current, stale) {
    current.classList.toggle('time-schedule__lineup--stale', stale);
    var badge = current.querySelector('[data-lineup-planned]');
    if (badge) badge.textContent = stale ? '時刻は未更新' : '予定時刻';
    var message = current.querySelector('[data-lineup-error]');
    if (message && !stale) message.hidden = true;
  }

  // text はこの一覧を作るのに送ったフォームの値(置き換えた後にフォームから読み直すと、送った後に書き換えた値と混ざる)。
  function replace(html, text) {
    var current = editor();
    var template = document.createElement('template');
    template.innerHTML = html.trim();
    var next = template.content.querySelector(EDITOR);
    if (!current || !next) return showError(0, '');

    var anchorRow = findRow(current, state.anchor) || firstVisibleRow(current);
    var anchorKey = rowKey(anchorRow);
    var top = anchorRow ? anchorRow.getBoundingClientRect().top : null;
    var focus = describeFocus(current);
    var help = current.querySelector('.time-schedule__lineup-help');
    var nextHelp = next.querySelector('.time-schedule__lineup-help');
    if (help && nextHelp) nextHelp.open = help.open;

    current.parentNode.replaceChild(next, current);
    syncOrder(next);
    next.dataset.lineupRendered = text;
    document.dispatchEvent(new CustomEvent('time-schedule:lineup-replaced'));
    markEdited();

    var after = findRow(next, anchorKey);
    // ページ全体の滑らかなスクロール指定があっても、位置合わせは一度に行う(動いて見えないように)。
    if (after && top !== null) window.scrollBy({ top: after.getBoundingClientRect().top - top, left: 0, behavior: 'instant' });
    restoreFocus(next, focus);
  }

  // 演奏回数を変えた曲に合わせてサーバーが直した出演順を、設定フォームの schedule[order] にも入れる。
  function syncOrder(next) {
    var element = form();
    var input = element && element.querySelector('#schedule_order');
    if (input && next.dataset.orderApplied) input.value = next.dataset.orderApplied;
  }

  document.addEventListener('change', function (event) {
    var target = event.target;
    if (!target || !target.closest) return;
    var current = editor();
    if (!current) return;
    if (current.contains(target)) {
      if (target.classList.contains('time-schedule__pick-input')) schedule(target.closest(ROW));
      return;
    }
    // 設定フォームの値(開始時刻・持ち時間など)を変えたときも、その値での予定時刻にする。
    if (target.form && target.form === form()) schedule(null);
  });

  document.addEventListener('click', function (event) {
    var button = event.target.closest && event.target.closest('[data-lineup-rounds]');
    if (!button || !button.closest(EDITOR)) return;
    event.preventDefault();
    var input = document.querySelector('[data-lineup-rounds-input="' + button.dataset.song + '"]');
    if (!input) return;
    input.value = button.dataset.lineupRounds;
    schedule(button.closest(ROW));
  });

  document.addEventListener('time-schedule:order-changed', function (event) {
    var active = document.activeElement;
    var row = active && event.target.contains(active) ? active.closest(ROW) : null;
    schedule(row || null);
  });

  function setup() {
    var element = form();
    var current = editor();
    if (!element || !current || element.dataset.lineupBaseline !== undefined) return;
    element.dataset.lineupBaseline = canonical(query());
    current.dataset.lineupRendered = query();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', setup);
  else setup();
  document.addEventListener('turbolinks:load', setup);
})();
