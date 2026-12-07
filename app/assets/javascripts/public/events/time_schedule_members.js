// タイムスケジュール作成の「演奏メンバーを調整」(app/views/public/event_time_schedules/_members.html.haml)。
// - 採用方法に合わせて、チェック欄(同じ回に出演)・1回目/2回目の欄を出し入れする。隠した欄は disabled にして送らない
//   (選んだ内容は残るので、採用方法を戻すと元の選択に戻る)。
// - 横の一覧(曲別の演奏メンバー・人別の出演状況)と候補の「エントリー○曲 → 出演○曲（○回）」を、編集中の選択から数え直す。
//   規則は Events::TimeScheduleMembers / Events::TimeScheduleOverview と同じ。進行表・Excelは再計算で確定する。
// - スマホ(992px未満)では一覧を下から開くパネルにし、開閉してもページのスクロール位置(編集位置)は動かさない。
(function () {
  var MOBILE_QUERY = '(max-width: 991.98px)';

  function togetherLabel(count) {
    if (count === 0) return '選んでください';
    if (count === 1) return '1人で演奏';
    if (count === 2) return '2人で1回演奏（ツイン）';
    return count + '人で1回演奏';
  }

  function setSlot(slot, visible) {
    if (!slot) return;
    slot.hidden = !visible;
    if (slot.tagName === 'FIELDSET') {
      slot.disabled = !visible;
    } else {
      var select = slot.querySelector('select');
      if (select) select.disabled = !visible;
    }
  }

  function updatePart(part) {
    var mode = part.querySelector('[data-member-mode]').value;
    var twin = part.getAttribute('data-twin-allowed') === 'true';
    var picks = part.querySelector('[data-member-slot="picks"]');
    setSlot(picks, mode === 'together');
    setSlot(part.querySelector('[data-member-slot="first"]'), twin ? mode === 'double' : true);
    setSlot(part.querySelector('[data-member-slot="second"]'), mode === 'double');
    part.querySelector('[data-member-label="first"]').textContent = mode === 'double' ? '1回目' : '採用する人';
    if (picks) {
      var count = picks.querySelectorAll('[data-member-pick]:checked').length;
      picks.querySelector('[data-member-together]').textContent = togetherLabel(count);
    }
  }

  function intValue(value) {
    var number = parseInt(value, 10);
    return isNaN(number) ? null : number;
  }

  // 調整欄の今の選択。{ 曲ID: { パート: { mode, picks, first, second } } }
  function readChoices(section) {
    var choices = {};
    Array.prototype.forEach.call(section.querySelectorAll('[data-member-song]'), function (songItem) {
      var songId = songItem.getAttribute('data-member-song');
      choices[songId] = {};
      Array.prototype.forEach.call(songItem.querySelectorAll('[data-member-part]'), function (part) {
        var picks = Array.prototype.filter.call(part.querySelectorAll('[data-member-pick]'), function (box) {
          return box.checked;
        }).map(function (box) { return intValue(box.value); });
        choices[songId][part.getAttribute('data-member-part')] = {
          mode: part.querySelector('[data-member-mode]').value,
          picks: picks,
          first: intValue(part.querySelector('select[name$="[first]"]').value),
          second: intValue(part.querySelector('select[name$="[second]"]').value)
        };
      });
    });
    return choices;
  }

  // 回ごとの採用者(会員IDの配列)。null は未確定。
  function assigned(part, choice, round) {
    if (!part.adjust) return part.candidates;
    if (!choice || !choice.mode) return null;
    var isCandidate = function (id) { return id !== null && part.candidates.indexOf(id) !== -1; };
    if (choice.mode === 'together') {
      var picked = part.candidates.filter(function (id) { return choice.picks.indexOf(id) !== -1; });
      return picked.length ? picked : null;
    }
    if (choice.mode === 'single') return isCandidate(choice.first) ? [choice.first] : null;
    if (choice.mode === 'double') {
      if (choice.first !== null && choice.first === choice.second) return null;
      var id = round === 1 ? choice.first : choice.second;
      return isCandidate(id) ? [id] : null;
    }
    return null;
  }

  function compute(data, choices) {
    var names = {};
    data.people.forEach(function (person) { names[person.id] = person.name; });
    var join = function (ids) { return ids.map(function (id) { return names[id]; }).join('・'); };
    var rows = [];
    var appearances = {}; // 会員ID => { 曲ID => { list: [[回, 回数, パート...]], pending } }
    data.songs.forEach(function (song) {
      var songChoices = choices[String(song.id)] || {};
      var rounds = song.parts.some(function (part) {
        return part.adjust && songChoices[part.key] && songChoices[part.key].mode === 'double';
      }) ? 2 : 1;
      for (var round = 1; round <= rounds; round++) {
        var parts = song.parts.map(function (part) {
          var people = assigned(part, songChoices[part.key], round);
          part.candidates.forEach(function (id) {
            var bySong = appearances[id] = appearances[id] || {};
            var record = bySong[song.id] = bySong[song.id] || { list: {}, pending: false };
            if (people === null) record.pending = true;
            else if (people.indexOf(id) !== -1) (record.list[round] = record.list[round] || { rounds: rounds, labels: [] }).labels.push(part.label);
          });
          if (part.candidates.length === 0) return { label: part.label, names: data.labels.recruiting, state: 'recruiting' };
          if (people === null) return { label: part.label, names: data.labels.pending + '（候補：' + join(part.candidates) + '）', state: 'pending' };
          return { label: part.label, names: join(people), state: 'assigned' };
        });
        var title = song.title + (rounds === 1 ? '' : '（' + round + '回目）') + (song.artist ? ' / ' + song.artist : '');
        rows.push({ title: title, parts: parts });
      }
    });
    var people = data.people.map(function (person) {
      var total = 0;
      var songs = 0;
      var entries = person.entries.map(function (entry) {
        var record = (appearances[person.id] || {})[entry.songId];
        var text;
        if (!entry.established) {
          text = '未成立（進行表に載りません）';
        } else {
          var adopted = Object.keys(record ? record.list : {}).sort().map(function (round) {
            var item = record.list[round];
            total += 1;
            return (item.rounds === 2 ? round + '回目 ' : '') + item.labels.join('・');
          });
          if (adopted.length) songs += 1;
          text = adopted.length ? '採用：' + adopted.join('／') : '採用なし';
          if (record && record.pending) text += '（' + data.labels.pending + 'あり）';
        }
        return { text: entry.title + '［' + entry.parts.join('・') + '］：' + text, established: entry.established };
      });
      var counts = 'エントリー' + person.entries.length + '曲 → 出演' + songs + '曲' + (total ? '（' + total + '回）' : '');
      if (person.bands.length) counts += '・バンド' + person.bands.length;
      return { id: person.id, name: person.name, counts: counts, entries: entries, bands: person.bands };
    });
    return { rows: rows, people: people };
  }

  function el(tag, className, text) {
    var node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function renderSongs(list, rows, pendingLabel) {
    list.textContent = '';
    rows.forEach(function (row) {
      var pending = row.parts.some(function (part) { return part.state === 'pending'; });
      var item = el('li', 'time-schedule__overview-song' + (pending ? ' time-schedule__overview-song--pending' : ''));
      var head = el('div', 'time-schedule__overview-song-head');
      head.appendChild(el('span', 'time-schedule__overview-song-title', row.title));
      if (pending) head.appendChild(el('span', 'time-schedule__members-chip time-schedule__members-chip--pending', pendingLabel));
      item.appendChild(head);
      var parts = el('ul', 'time-schedule__overview-parts');
      row.parts.forEach(function (part) {
        var partItem = el('li', 'time-schedule__overview-part time-schedule__overview-part--' + part.state);
        partItem.appendChild(el('span', 'time-schedule__overview-part-label', part.label));
        partItem.appendChild(el('span', 'time-schedule__overview-part-names', part.names));
        parts.appendChild(partItem);
      });
      item.appendChild(parts);
      list.appendChild(item);
    });
  }

  function renderPeople(list, people) {
    var open = {};
    Array.prototype.forEach.call(list.querySelectorAll('details[open]'), function (details) {
      open[details.getAttribute('data-person')] = true;
    });
    list.textContent = '';
    people.forEach(function (person) {
      var item = el('li');
      var details = el('details', 'time-schedule__overview-person');
      details.setAttribute('data-person', person.id);
      if (open[person.id]) details.open = true;
      var summary = el('summary', 'time-schedule__overview-person-summary');
      summary.appendChild(el('span', 'time-schedule__overview-person-name', person.name));
      summary.appendChild(el('span', 'time-schedule__overview-person-counts', person.counts));
      details.appendChild(summary);
      var items = el('ul', 'time-schedule__overview-person-items');
      person.entries.forEach(function (entry) {
        items.appendChild(el('li', entry.established ? '' : 'time-schedule__overview-person-item--unestablished', entry.text));
      });
      person.bands.forEach(function (band) {
        var parts = band.parts.length ? '［' + band.parts.join('・') + '］' : '';
        items.appendChild(el('li', 'time-schedule__overview-person-item--band', '🎸 ' + band.name + parts + '：バンド出演'));
      });
      details.appendChild(items);
      item.appendChild(details);
      list.appendChild(item);
    });
  }

  function updateCounts(section, people) {
    var counts = {};
    people.forEach(function (person) { counts[person.id] = person.counts; });
    Array.prototype.forEach.call(section.querySelectorAll('[data-member-counts]'), function (node) {
      var text = counts[node.getAttribute('data-member-counts')];
      if (text) node.textContent = text;
    });
    Array.prototype.forEach.call(section.querySelectorAll('option[data-person-id]'), function (option) {
      var text = counts[option.getAttribute('data-person-id')];
      if (text) option.textContent = option.getAttribute('data-person-name') + '：' + text;
    });
    // スマホ幅でプルダウンの直下に出す、選んでいる人の件数(未選択は空)。
    Array.prototype.forEach.call(section.querySelectorAll('[data-member-selected-counts]'), function (node) {
      var select = node.parentNode.querySelector('select');
      node.textContent = (select && counts[select.value]) || '';
    });
  }

  function recount(section) {
    var overview = section.querySelector('[data-overview]');
    var source = overview && overview.querySelector('[data-overview-data]');
    if (!source) return;
    var data = JSON.parse(source.textContent);
    var result = compute(data, readChoices(section));
    renderSongs(overview.querySelector('[data-overview-songs]'), result.rows, data.labels.pending);
    renderPeople(overview.querySelector('[data-overview-people]'), result.people);
    updateCounts(section, result.people);
    overview.querySelector('[data-overview-dirty]').hidden = false;
  }

  function selectTab(overview, name) {
    Array.prototype.forEach.call(overview.querySelectorAll('[data-overview-tab]'), function (tab) {
      tab.setAttribute('aria-selected', String(tab.getAttribute('data-overview-tab') === name));
    });
    Array.prototype.forEach.call(overview.querySelectorAll('[data-overview-panel]'), function (panel) {
      panel.hidden = panel.getAttribute('data-overview-panel') !== name;
    });
  }

  function setSheet(section, open) {
    var overview = section.querySelector('[data-overview]');
    var toggle = section.querySelector('[data-overview-open]');
    overview.classList.toggle('is-open', open);
    if (toggle) toggle.setAttribute('aria-expanded', String(open));
  }

  // スマホでは、調整欄が画面に見えている間だけ「曲別・人別の一覧」ボタンを出す。
  function watchToggle(section) {
    var toggle = section.querySelector('[data-overview-open]');
    if (!toggle || !window.IntersectionObserver) {
      if (toggle) toggle.hidden = false;
      return;
    }
    var visible = false;
    var refresh = function () { toggle.hidden = !(visible && section.open); };
    new IntersectionObserver(function (entries) {
      visible = entries[0].isIntersecting;
      refresh();
    }).observe(section);
    section.addEventListener('toggle', function () {
      if (!section.open) setSheet(section, false);
      refresh();
    });
  }

  function setup() {
    var section = document.getElementById('time-schedule-members');
    if (!section || section.getAttribute('data-members-ready')) return;
    section.setAttribute('data-members-ready', 'true');
    watchToggle(section);
  }

  document.addEventListener('change', function (event) {
    var target = event.target;
    var section = target.closest && target.closest('#time-schedule-members');
    if (!section) return;
    var part = target.closest('[data-member-part]');
    if (!part) return;
    updatePart(part);
    recount(section);
  });

  document.addEventListener('click', function (event) {
    var target = event.target;
    var section = target.closest && target.closest('#time-schedule-members');
    if (!section) return;
    var tab = target.closest('[data-overview-tab]');
    if (tab) selectTab(section.querySelector('[data-overview]'), tab.getAttribute('data-overview-tab'));
    if (target.closest('[data-overview-open]')) setSheet(section, !section.querySelector('[data-overview]').classList.contains('is-open'));
    if (target.closest('[data-overview-close]')) setSheet(section, false);
  });

  document.addEventListener('keydown', function (event) {
    if (event.key !== 'Escape') return;
    var section = document.getElementById('time-schedule-members');
    if (section && window.matchMedia(MOBILE_QUERY).matches) setSheet(section, false);
  });

  document.addEventListener('DOMContentLoaded', setup);
  document.addEventListener('turbolinks:load', setup);
})();
