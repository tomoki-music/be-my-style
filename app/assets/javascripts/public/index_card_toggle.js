// コミュニティ・イベント・活動報告一覧(スマホ)で、カードごとの詳細を開閉する。
// イベント楽曲一覧(song_rows_toggle.js)と同じく、クラスの付け外しと aria-expanded・ラベルの切替だけを行う。
// PC(768px以上)ではボタンを出さず、CSSで常に全体を表示する。
(function () {
  var CARD_SELECTOR = '.index-card';
  var TOGGLE_SELECTOR = '.index-card__toggle';
  var OPEN_CLASS = 'is-open';

  document.addEventListener('click', function (event) {
    var button = event.target.closest && event.target.closest(TOGGLE_SELECTOR);
    if (!button) return;
    var card = button.closest(CARD_SELECTOR);
    if (!card) return;
    event.preventDefault();
    var open = !card.classList.contains(OPEN_CLASS);
    card.classList.toggle(OPEN_CLASS, open);
    button.setAttribute('aria-expanded', open ? 'true' : 'false');
    var label = button.querySelector('.index-card__toggle-label');
    if (label) label.textContent = open ? button.dataset.labelClose : button.dataset.labelOpen;
  });
})();
