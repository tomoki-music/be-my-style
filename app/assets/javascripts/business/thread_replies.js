// スレッドのメッセージへの返信(app/views/business/project_threads/_message.html.haml / business/chat/_composer.html.haml)。
// - 吹き出しの「返信」: 入力欄に返信先の投稿者名と抜粋を出し、hidden の reply_to_id に入れる。入力欄を隠していたら開く。
// - 入力欄の × : 返信をやめて通常の投稿に戻す。
// - スタンプ(入力欄とは別のフォーム)を送るときも、選んでいる返信先を付ける。
// - 返信の吹き出しの引用: 元のメッセージへ移動して強調する。同じページに無ければリンク先(元のメッセージの位置)へ移る。
// 返信先が変わったら入力欄に business-composer:reply-changed を送る(下書きの保存が受け取る)。
(function () {
  'use strict';

  var HIGHLIGHT_CLASS = 'is-reply-highlighted';
  var HIGHLIGHT_MS = 2400;

  function composerParts() {
    var composer = document.querySelector('[data-thread-dock] [data-business-composer]');
    if (!composer) return null;
    var box = composer.querySelector('[data-composer-reply]');
    var input = composer.querySelector('[data-composer-reply-id]');
    if (!box || !input) return null;
    return {
      composer: composer,
      box: box,
      input: input,
      author: box.querySelector('[data-composer-reply-author]'),
      excerpt: box.querySelector('[data-composer-reply-excerpt]'),
      textarea: composer.querySelector('.business-composer__textarea')
    };
  }

  // reply: { id, author, excerpt } または null(返信をやめる)
  function setReply(parts, reply, options) {
    options = options || {};
    parts.input.value = reply ? String(reply.id) : '';
    parts.author.textContent = reply ? reply.author : '';
    parts.excerpt.textContent = reply ? reply.excerpt : '';
    parts.box.hidden = !reply;
    if (!options.silent) {
      parts.composer.dispatchEvent(new CustomEvent('business-composer:reply-changed', { bubbles: true, detail: { replyToId: reply ? reply.id : null } }));
    }
  }

  // 下書きの復元などから使う。返信先の吹き出しが画面に無ければ(削除済み・別スレッド)設定せず false を返す。
  function setReplyById(id, options) {
    var parts = composerParts();
    if (!parts) return false;
    var button = id ? document.querySelector('[data-reply-to="' + String(id).replace(/[^0-9]/g, '') + '"]') : null;
    if (!button) {
      setReply(parts, null, options);
      return false;
    }
    setReply(parts, replyFromButton(button), options);
    return true;
  }

  function currentReplyId() {
    var parts = composerParts();
    return parts && parts.input.value ? parts.input.value : null;
  }

  function replyFromButton(button) {
    return { id: button.dataset.replyTo, author: button.dataset.replyAuthor, excerpt: button.dataset.replyExcerpt };
  }

  window.BusinessThreadReplies = { setById: setReplyById, currentId: currentReplyId };

  document.addEventListener('click', function (event) {
    var replyButton = event.target.closest('[data-reply-to]');
    if (replyButton) {
      var parts = composerParts();
      if (!parts) return;
      event.preventDefault();
      setReply(parts, replyFromButton(replyButton));
      var dock = parts.composer.closest('[data-thread-dock]');
      dock.dispatchEvent(new CustomEvent('thread-dock:open'));
      // 読んでいる位置を動かさない(入力欄は画面下部に固定されている)。
      if (parts.textarea) parts.textarea.focus({ preventScroll: true });
      return;
    }

    var cancel = event.target.closest('[data-composer-reply-cancel]');
    if (cancel) {
      var current = composerParts();
      if (!current) return;
      event.preventDefault();
      setReply(current, null);
      if (current.textarea) current.textarea.focus({ preventScroll: true });
      return;
    }

    var jump = event.target.closest('[data-reply-jump]');
    if (jump) {
      var target = document.getElementById('post-project_chat-' + jump.dataset.replyJump);
      // 同じページに無ければ、リンク先(元のメッセージの位置)へ移る。移った先でも強調する(下の turbolinks:load)。
      if (!target) return;
      event.preventDefault();
      if (window.history && window.history.replaceState) window.history.replaceState(window.history.state, '', '#' + target.id);
      highlight(target, true);
    }
  });

  // スタンプは入力欄とは別のフォームで送るため、送る直前に返信先を付ける。
  document.addEventListener('submit', function (event) {
    var form = event.target;
    if (!form.matches || !form.matches('[data-thread-dock] .stamp-picker__form')) return;
    var replyId = currentReplyId();
    var existing = form.querySelector('input[name="project_chat[reply_to_id]"]');
    if (!replyId) {
      if (existing) existing.remove();
      return;
    }
    if (!existing) {
      existing = document.createElement('input');
      existing.type = 'hidden';
      existing.name = 'project_chat[reply_to_id]';
      form.appendChild(existing);
    }
    existing.value = replyId;
  }, true);

  function highlight(target, scroll) {
    if (scroll) {
      var reduce = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
      target.scrollIntoView({ block: 'center', behavior: reduce ? 'auto' : 'smooth' });
    }
    target.classList.remove(HIGHLIGHT_CLASS);
    // 同じ投稿を続けて選んでも、もう一度強調を見せる。
    void target.offsetWidth;
    target.classList.add(HIGHLIGHT_CLASS);
    if (!target.hasAttribute('tabindex')) target.setAttribute('tabindex', '-1');
    target.focus({ preventScroll: true });
    clearTimeout(target._replyHighlightTimer);
    target._replyHighlightTimer = setTimeout(function () { target.classList.remove(HIGHLIGHT_CLASS); }, HIGHLIGHT_MS);
  }

  // 通知・別ページの引用から #post-project_chat-ID 付きで開いたとき(移動はブラウザが済ませている)。
  function highlightFromHash() {
    var hash = window.location.hash;
    if (!/^#post-project_chat-\d+$/.test(hash)) return;
    var target = document.getElementById(hash.slice(1));
    if (target && target.classList.contains('ba-bubble')) highlight(target, false);
  }
  document.addEventListener('turbolinks:load', highlightFromHash);
  window.addEventListener('hashchange', highlightFromHash);
})();
