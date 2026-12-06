// タイムスケジュール作成の「出演順を編集」(app/views/public/event_time_schedules/_order_editor.html.haml)。
// 「上へ」「下へ」「○番目へ」で一覧の行を動かし、番号・移動先の選択肢・「この順番で再計算」の値を揃えるだけ。
// ドラッグは使わない(スマホでも同じ操作にする)。再計算と順番の検証はサーバー側で行う。
(function () {
  var EDITOR = '[data-order-editor]';

  function items(editor) {
    return Array.prototype.slice.call(editor.querySelectorAll('[data-order-list] > li'));
  }

  function refresh(editor) {
    var list = items(editor);
    list.forEach(function (item, index) {
      item.querySelector('.time-schedule__order-number').textContent = index + 1;
      item.querySelector('[data-order-move="up"]').disabled = index === 0;
      item.querySelector('[data-order-move="down"]').disabled = index === list.length - 1;
      item.querySelector('[data-order-jump]').value = String(index + 1);
    });
    var apply = editor.querySelector('[data-order-apply]');
    if (apply) apply.value = list.map(function (item) { return item.dataset.token; }).join(',');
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
})();
