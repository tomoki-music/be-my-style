// メンバーリスト(集金用)の確認画面。行ごとの請求額と集金予定合計を、入力・チェックの切り替えに合わせて更新する。
// 計算は Events::MemberPaymentList と同じ: 両方出演でチェックONならセッション請求額は0円、
// 未入力(空欄)は0円とは区別して「未入力」と表示する。チェックを外すと、隠していた入力欄の額(元の額か編集済みの額)に戻る。
(function () {
  var AMOUNT_FORMAT = /^\d+$/;
  var MAX_AMOUNT = 1000000;

  function parseAmount(input) {
    if (!input) return { state: 'none' };
    var raw = input.value.trim();
    if (raw === '') return { state: 'blank' };
    if (!AMOUNT_FORMAT.test(raw) || Number(raw) > MAX_AMOUNT) return { state: 'invalid' };
    return { state: 'ok', value: Number(raw) };
  }

  function yen(value) {
    return value.toLocaleString('ja-JP') + '円';
  }

  function setup() {
    var form = document.getElementById('member-payment-list-form');
    if (!form || form.dataset.memberPaymentListReady) return;
    form.dataset.memberPaymentListReady = '1';

    var waive = form.querySelector('.member-payment-list__waive-input');
    var bandFee = form.querySelector('.member-payment-list__band-fee-input');
    var applyButton = form.querySelector('.member-payment-list__band-fee-apply');
    var rows = Array.prototype.slice.call(form.querySelectorAll('.member-payment-list__row'));
    var grandTotal = form.querySelector('.member-payment-list__grand-total-value');
    var pending = form.querySelector('.member-payment-list__pending');

    function bandInputs() {
      return Array.prototype.slice.call(form.querySelectorAll('.member-payment-list__band-input'));
    }

    function recalc() {
      var total = 0;
      var incomplete = 0;
      rows.forEach(function (row) {
        var waived = row.dataset.kind === 'both' && waive && waive.checked;
        row.classList.toggle('member-payment-list__row--waived', !!waived);

        var parts = [parseAmount(row.querySelector('.member-payment-list__band-input'))];
        if (!waived) parts.push(parseAmount(row.querySelector('.member-payment-list__session-input')));

        var rowTotal = 0;
        var label = null;
        parts.forEach(function (part) {
          if (part.state === 'ok') rowTotal += part.value;
          if (part.state === 'blank' && !label) label = '未入力あり';
          if (part.state === 'invalid') label = '金額が正しくありません';
        });
        row.classList.toggle('member-payment-list__row--incomplete', !!label);
        row.querySelector('.member-payment-list__row-total-value').textContent = label || yen(rowTotal);
        if (label) incomplete += 1;
        total += rowTotal;
      });

      grandTotal.textContent = yen(total);
      grandTotal.dataset.total = String(total);
      pending.hidden = incomplete === 0;
      pending.textContent = incomplete === 0 ? '' :
        '金額が未入力・不正な人が' + incomplete + '人います（入力済みの分だけを合計しています）。無料の場合は 0 を入力してください。';
    }

    function applyCommon(overwrite) {
      if (!bandFee) return;
      bandInputs().forEach(function (input) {
        if (!overwrite && input.dataset.edited === '1') return;
        input.value = bandFee.value;
        if (overwrite) delete input.dataset.edited;
      });
      recalc();
    }

    form.addEventListener('input', function (event) {
      var target = event.target;
      if (target.classList.contains('member-payment-list__band-input')) target.dataset.edited = '1';
      if (target === bandFee) {
        applyCommon(false);
        return;
      }
      recalc();
    });
    form.addEventListener('change', recalc);
    if (applyButton) applyButton.addEventListener('click', function () { applyCommon(true); });

    // 入力エラーで表示し直したとき、共通額と違う値は個別に変えた額として扱う(共通額の変更で上書きしない)。
    if (bandFee) {
      bandInputs().forEach(function (input) {
        if (input.value !== '' && input.value !== bandFee.value) input.dataset.edited = '1';
      });
    }
    recalc();
  }

  document.addEventListener('turbolinks:load', setup);
  document.addEventListener('DOMContentLoaded', setup);
})();
