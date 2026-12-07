// タイムスケジュール作成の「演奏メンバーを調整」(app/views/public/event_time_schedules/_members.html.haml)。
// 採用方法に合わせて1人目・2人目の欄を出し入れし、見出しを「1回目/2回目」「1人目/2人目」に変えるだけ。
// 隠した欄の値は送らないよう空にする。候補との照合・採用結果の反映はサーバー側(Events::TimeScheduleMembers)。
(function () {
  var LABELS = {
    single: ['採用する人', '2回目'],
    double: ['1回目', '2回目'],
    twin: ['1人目', '2人目'],
    all: ['採用する人', '2回目']
  };

  function update(part) {
    var mode = part.querySelector('[data-member-mode]').value;
    var labels = LABELS[mode] || LABELS.single;
    var first = part.querySelector('[data-member-slot="first"]');
    var second = part.querySelector('[data-member-slot="second"]');
    var needsFirst = mode !== 'all';
    var needsSecond = mode === 'double' || mode === 'twin';
    part.querySelector('[data-member-label="first"]').textContent = labels[0];
    part.querySelector('[data-member-label="second"]').textContent = labels[1];
    first.hidden = !needsFirst;
    second.hidden = !needsSecond;
    if (!needsFirst) first.querySelector('select').value = '';
    if (!needsSecond) second.querySelector('select').value = '';
  }

  document.addEventListener('change', function (event) {
    var select = event.target.closest && event.target.closest('[data-member-mode]');
    if (!select) return;
    var part = select.closest('[data-member-part]');
    if (part) update(part);
  });
})();
