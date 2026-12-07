require "rails_helper"

RSpec.describe Events::TimeSchedule, "演奏メンバーを調整" do
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, event_start_time: Time.zone.local(2030, 1, 12, 17, 0),
                                                 event_end_time: Time.zone.local(2030, 1, 12, 22, 0),
                                                 event_entry_deadline: Time.zone.local(2030, 1, 5, 18, 0))
                .tap { |record| record.songs.each(&:destroy!) }
  end
  let(:now) { Time.zone.local(2030, 1, 1, 12, 0) }
  let(:people) do
    Hash.new do |hash, name|
      hash[name] = FactoryBot.create(:customer, name: name).tap do |customer|
        CommunityCustomer.find_or_create_by!(customer: customer, community: event.community)
      end
    end
  end
  let(:position) { [0] }

  # parts: { "Drums" => ["A", "B"] } は Drums の1枠に A・B がエントリー。配列の配列は枠を分ける。
  def song(name, parts)
    record = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    parts.each do |part, names|
      slots = names.first.is_a?(Array) ? names : [names]
      slots.each do |slot_names|
        join_part = FactoryBot.create(:join_part, song: record, join_part_name: part)
        slot_names.each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
      end
    end
    record
  end

  def band(name, drum:, songs:)
    created = songs.map { |title| FactoryBot.create(:song, event: event, song_name: title, position: position[0] += 1) }
    event.event_bands.create!(name: name, selected_song_ids: created.map(&:id)).tap do |record|
      record.members.create!(part_name: "Drums", customer: people[drum])
    end
  end

  def settings(members: nil, **overrides)
    bands = event.event_bands.order(:id).to_a
    params = Events::TimeScheduleSettings::DEFAULTS.merge(start_time: "17:00", end_time: "22:00", break_count: 0,
                                                          changeover_minutes: 10).merge(overrides)
    params[:members] = members if members
    Events::TimeScheduleSettings.from_params(event, bands, params).tap { |value| expect(value.errors).to eq [] }
  end

  def schedule(**options)
    described_class.new(event.reload, settings(**options), now: now)
  end

  def id(name)
    people[name].id.to_s
  end

  # セッション行の [内容, ドラム, ベース, メモ]。
  def session_rows(result)
    result.table_rows.select { |cells| cells[4] == "セッション" }.map { |cells| [cells[5], cells[6], cells[7], cells[8]] }
  end

  describe "1. Dr候補3人から1人を採用" do
    let!(:target) { song("曲A", "Vocal" => ["ボーカル"], "Drums" => %w[ドラム1 ドラム2 ドラム3], "Bass" => ["ベース"]) }

    it "選ぶ前は要調整で、候補を採用済みとしては載せない" do
      result = schedule

      expect(session_rows(result)).to eq [[
        "曲A\n担当：Vo ボーカル／Ba ベース／Dr 要調整（候補：ドラム1・ドラム2・ドラム3）",
        "要調整（候補：ドラム1・ドラム2・ドラム3）", "ベース",
        "要調整：Drの担当者を「演奏メンバーを調整」で選んでください。"
      ]]
      expect(result.members.pending_count).to eq 1
      expect(result.summary_lines.to_h["演奏メンバー"]).to include("要調整1件")
      expect(result).to be_warnings
    end

    it "1人に絞ると1枠で、採用したDrだけが載る" do
      result = schedule(members: { target.id.to_s => { "Drums" => { mode: "single", first: id("ドラム2") } } })

      expect(session_rows(result)).to eq [["曲A\n担当：Vo ボーカル／Ba ベース／Dr ドラム2", "ドラム2", "ベース", ""]]
      expect(result.members.pending_count).to eq 0
      expect(result.minute_coefficients[:session_song_minutes]).to eq 1
      expect(result).not_to be_warnings
    end
  end

  describe "2. Ba候補2人・Dr候補2人をそれぞれ交代" do
    let!(:target) { song("曲B", "Vocal" => ["ボーカル"], "Bass" => %w[ベース1 ベース2], "Drums" => %w[ドラム1 ドラム2]) }

    it "合計2枠で、各回のBa・Drは各1人。1回目・2回目の入れ替えで組み合わせが変わる" do
      choices = { target.id.to_s => { "Bass" => { mode: "double", first: id("ベース1"), second: id("ベース2") },
                                      "Drums" => { mode: "double", first: id("ドラム2"), second: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map { |row| row.values_at(0, 1, 2) }).to eq [
        ["曲B（1回目）\n担当：Vo ボーカル／Ba ベース1／Dr ドラム2", "ドラム2", "ベース1"],
        ["曲B（2回目）\n担当：Vo ボーカル／Ba ベース2／Dr ドラム1", "ドラム1", "ベース2"]
      ]
      expect(result.minute_coefficients[:session_song_minutes]).to eq 2
      expect(result.summary_lines.to_h["内訳"]).to include("セッション2枠（1曲は2回演奏）×8分")
      expect(result.members.combination_lines(target.reload)).to eq ["1回目：Ba ベース1・Dr ドラム2", "2回目：Ba ベース2・Dr ドラム1"]
    end

    it "Baだけ交代でDrを1人に絞ると、Drは両方の回を担当する" do
      choices = { target.id.to_s => { "Bass" => { mode: "double", first: id("ベース1"), second: id("ベース2") },
                                      "Drums" => { mode: "single", first: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map(&:first)).to eq [
        "曲B（1回目）\n担当：Vo ボーカル／Ba ベース1／Dr ドラム1（両方の回を担当）",
        "曲B（2回目）\n担当：Vo ボーカル／Ba ベース2／Dr ドラム1（両方の回を担当）"
      ]
      expect(result.members.both_rounds_label(target.reload)).to eq "Dr ドラム1"
    end

    it "2回目が未選択なら、2枠のうち2回目のBaは要調整のまま" do
      choices = { target.id.to_s => { "Bass" => { mode: "double", first: id("ベース1") },
                                      "Drums" => { mode: "single", first: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map { |row| row.values_at(2, 3) }).to eq [
        ["ベース1", ""],
        ["要調整（候補：ベース1・ベース2）", "要調整：Baの担当者を「演奏メンバーを調整」で選んでください。"]
      ]
    end
  end

  describe "3. ツイン" do
    let!(:target) do
      song("曲C", "Vocal" => %w[ボーカル1 ボーカル2], "Guitar" => %w[ギター1 ギター2], "Bass" => %w[ベース1 ベース2],
                  "Drums" => ["ドラム"])
    end

    it "ツインVo・ツインGtは1枠に2人が載る" do
      choices = { target.id.to_s => { "Vocal" => { mode: "twin", first: id("ボーカル1"), second: id("ボーカル2") },
                                      "Guitar" => { mode: "twin", first: id("ギター2"), second: id("ギター1") },
                                      "Bass" => { mode: "single", first: id("ベース2") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map(&:first)).to eq [
        "曲C\n担当：Vo ボーカル1・ボーカル2（ツイン）／Gt ギター2・ギター1（ツイン）／Ba ベース2／Dr ドラム"
      ]
      expect(result.minute_coefficients[:session_song_minutes]).to eq 1
    end

    it "Baのツインはサーバー側で受け付けず、理由を出して要調整にする" do
      choices = { target.id.to_s => { "Bass" => { mode: "twin", first: id("ベース1"), second: id("ベース2") } } }
      result = schedule(members: choices)
      bass = result.members.adjust_groups(target.id).find { |group| group.key == "Bass" }

      expect(bass.problems).to eq ["Baはツインにできません（ツインはVo・Gtだけ。Baは各回1人までです）。"]
      expect(session_rows(result).first[2]).to eq "要調整（候補：ベース1・ベース2）"
      expect(session_rows(result).first[3]).to include("Vo・Gt・Baの担当者を「演奏メンバーを調整」で選び直してください。")
    end
  end

  describe "3-2. Vo・Gtの募集枠が足りている曲(Gt 2枠・候補2人、1曲8分)" do
    let!(:target) do
      song("二本ギター曲", "Vocal" => ["ボーカル"], "Guitar" => [["ギター1"], ["ギター2"]], "Bass" => ["ベース"],
                           "Drums" => ["ドラム"])
    end

    def guitar(result)
      result.members.groups(target.id).find { |group| group.key == "Guitar" }
    end

    def session_minutes(result)
      result.rows.select { |row| row.kind == :session }.sum(&:minutes)
    end

    it "① 未編集なら調整欄に出しつつ、初期値はツイン・1回演奏で2人とも載せる(8分)" do
      result = schedule(session_song_minutes: 8)

      expect(result.members.adjustable_songs).to eq [target.id]
      expect(guitar(result).effective_choice).to eq("mode" => "twin", "first" => people["ギター1"].id,
                                                    "second" => people["ギター2"].id)
      expect(guitar(result)).not_to be_customized
      expect(guitar(result).modes).to eq %w[twin single double]
      expect(session_rows(result)).to eq [[
        "二本ギター曲\n担当：Vo ボーカル／Gt ギター1・ギター2（ツイン）／Ba ベース／Dr ドラム", "ドラム", "ベース", ""
      ]]
      expect(session_minutes(result)).to eq 8
      expect(result.members.pending_count).to eq 0
      expect(result.members).not_to be_customized
      expect(result).not_to be_warnings
    end

    it "初期値と同じ内容が送られても未編集として扱う" do
      choices = { target.id.to_s => { "Guitar" => { mode: "twin", first: id("ギター1"), second: id("ギター2") } } }
      result = schedule(members: choices)

      expect(guitar(result)).not_to be_customized
      expect(result.members).not_to be_customized
    end

    it "② 1人に絞ると、選んだ人だけで1回(8分)" do
      choices = { target.id.to_s => { "Guitar" => { mode: "single", first: id("ギター2") } } }
      result = schedule(session_song_minutes: 8, members: choices)

      expect(session_rows(result)).to eq [["二本ギター曲\n担当：Vo ボーカル／Gt ギター2／Ba ベース／Dr ドラム", "ドラム", "ベース", ""]]
      expect(session_minutes(result)).to eq 8
      expect(result.members).to be_customized
    end

    it "③ 交代・2回演奏にすると各回1人ずつ(16分)" do
      choices = { target.id.to_s => { "Guitar" => { mode: "double", first: id("ギター1"), second: id("ギター2") } } }
      result = schedule(session_song_minutes: 8, members: choices)

      expect(session_rows(result).map(&:first)).to eq [
        "二本ギター曲（1回目）\n担当：Vo ボーカル／Gt ギター1／Ba ベース／Dr ドラム",
        "二本ギター曲（2回目）\n担当：Vo ボーカル／Gt ギター2／Ba ベース／Dr ドラム"
      ]
      expect(session_minutes(result)).to eq 16
    end

    it "3枠に3人が別々に入っている曲は、未編集なら先頭2人に絞らず全員で1回" do
      trio = song("三本ギター曲", "Vocal" => ["ボーカル"], "Guitar" => [["ギター1"], ["ギター2"], ["ギター3"]],
                                  "Drums" => ["ドラム"])
      result = schedule
      group = result.members.groups(trio.id).find { |candidate| candidate.key == "Guitar" }

      expect(group.effective_choice).to eq("mode" => "all")
      expect(group.modes).to eq %w[twin all single double]
      expect(session_rows(result).find { |row| row[0].start_with?("三本ギター曲") }[0])
        .to eq "三本ギター曲\n担当：Vo ボーカル／Gt ギター1・ギター2・ギター3／Dr ドラム"

      changed = schedule(members: { trio.id.to_s => { "Guitar" => { mode: "twin", first: id("ギター3"), second: id("ギター1") } } })
      expect(session_rows(changed).find { |row| row[0].start_with?("三本ギター曲") }[0])
        .to include("Gt ギター3・ギター1（ツイン）")
    end

    it "募集枠より候補が多いGtは全員で演奏を受け付けない" do
      crowded = song("混雑曲", "Guitar" => [%w[ギター1 ギター2 ギター3]], "Drums" => ["ドラム"])
      result = schedule(members: { crowded.id.to_s => { "Guitar" => { mode: "all" } } })
      group = result.members.groups(crowded.id).find { |candidate| candidate.key == "Guitar" }

      expect(group.modes).to eq %w[twin single double]
      expect(group.problems).to eq ["Gtは全員で演奏にできません（募集枠より候補が多いため、採用する人を選んでください）。"]
    end

    it "Ba・Drは募集枠が足りていても各回1人まで(選ぶまで要調整)" do
      basses = song("二本ベース曲", "Bass" => [["ベース1"], ["ベース2"]], "Drums" => ["ドラム"])
      result = schedule
      group = result.members.groups(basses.id).find { |candidate| candidate.key == "Bass" }

      expect(group).not_to be_keeps_all_by_default
      expect(group.modes).to eq %w[single double]
      expect(group).to be_pending
    end
  end

  describe "4. ツインVo＋Dr交代、1曲8分" do
    let!(:target) { song("曲D", "Vocal" => %w[ボーカル1 ボーカル2], "Drums" => %w[ドラム1 ドラム2], "Bass" => ["ベース"]) }
    let!(:other) { song("曲E", "Vocal" => ["ボーカル3"], "Drums" => ["ドラム3"], "Bass" => ["ベース"]) }
    let!(:group) { band("バンドA", drum: "ドラム4", songs: %w[A曲1]) }
    let(:choices) do
      { target.id.to_s => { "Vocal" => { mode: "twin", first: id("ボーカル1"), second: id("ボーカル2") },
                            "Drums" => { mode: "double", first: id("ドラム1"), second: id("ドラム2") } } }
    end

    it "2枠・演奏計16分。調整前より1枠・8分増える" do
      before = schedule(session_song_minutes: 8)
      after = schedule(session_song_minutes: 8, members: choices)

      expect(before.minute_coefficients[:session_song_minutes]).to eq 2
      expect(after.minute_coefficients[:session_song_minutes]).to eq 3
      session_minutes = ->(result) { result.rows.select { |row| row.kind == :session }.sum(&:minutes) }
      expect(after.rows.select { |row| row.kind == :session && row.title.start_with?("曲D") }.sum(&:minutes)).to eq 16
      expect([session_minutes.call(before), session_minutes.call(after)]).to eq [16, 24]
      # 終了予定の差は、演奏+8分に、並びが変わった分の転換の増減が加わる。
      expect(after.total_minutes - before.total_minutes)
        .to eq 8 + (after.changeover_count - before.changeover_count) * 10
    end

    it "片方の回を離れた位置に動かしても、VoとDrの割り当てはその回についていく" do
      order = ["s#{target.id}-1", "b#{group.id}", "s#{other.id}", "s#{target.id}-2"].join(",")
      result = schedule(members: choices, order: order)

      expect(result.order_tokens).to eq order.split(",")
      expect(result.table_rows.select { |cells| %w[セッション バンド].include?(cells[4]) }.map { |cells| [cells[5].lines.first.chomp, cells[6]] }).to eq [
        ["曲D（1回目）", "ドラム1"], ["🎸 バンドA", "ドラム4"], ["曲E", "ドラム3"], ["曲D（2回目）", "ドラム2"]
      ]
      second = result.table_rows.find { |cells| cells[5].start_with?("曲D（2回目）") }
      expect(second[5]).to include("Vo ボーカル1・ボーカル2（ツイン）／Ba ベース／Dr ドラム2")
    end

    it "2回→1回に戻すと不要な枠だけ外し、他の出演順は保つ。1回→2回は元の位置に続けて置く" do
      order = ["s#{target.id}-1", "b#{group.id}", "s#{other.id}", "s#{target.id}-2"].join(",")
      single = { target.id.to_s => choices[target.id.to_s].merge("Drums" => { mode: "single", first: id("ドラム2") }) }
      result = schedule(members: single, order: order)

      expect(result).to be_order_adapted
      expect(result.order_tokens).to eq ["s#{target.id}", "b#{group.id}", "s#{other.id}"]

      back = schedule(members: choices, order: result.order_tokens.join(","))
      expect(back.order_tokens).to eq ["s#{target.id}-1", "s#{target.id}-2", "b#{group.id}", "s#{other.id}"]
    end

    it "時間の調整案を適用しても担当・出演順を引き継ぐ" do
      order = ["s#{target.id}-2", "b#{group.id}", "s#{other.id}", "s#{target.id}-1"].join(",")
      base = settings(members: choices, order: order, end_time: "18:00")
      current = described_class.new(event.reload, base, now: now)
      plans = Events::TimeScheduleAdjustments.new(event, base, schedule: current).plans

      expect(plans).not_to be_empty
      plans.each do |plan|
        expect(plan.settings.members).to eq base.members
        expect(plan.schedule.order_tokens).to eq order.split(",")
        expect(plan.schedule.table_rows.find { |cells| cells[5].start_with?("曲D（2回目）") }[6]).to eq "ドラム2"
      end
    end
  end

  describe "選び直しが要る指定" do
    let!(:target) { song("曲F", "Vocal" => ["ボーカル"], "Drums" => %w[ドラム1 ドラム2], "Bass" => %w[ベース1 ベース2]) }
    let!(:other) { song("曲G", "Vocal" => ["ボーカル"], "Drums" => ["ドラム3"], "Bass" => ["ベース"]) }

    def problems(result, key)
      result.members.adjust_groups(target.id).find { |group| group.key == key }.problems
    end

    it "別の曲・別のパートの候補、同じ人の二重指定を、曲・パートごとに示す" do
      choices = { target.id.to_s => { "Drums" => { mode: "double", first: id("ドラム1"), second: id("ドラム1") },
                                      "Bass" => { mode: "single", first: id("ドラム3") } } }
      result = schedule(members: choices)

      expect(problems(result, "Drums")).to eq ["Drに同じ人を2回指定しています。別の人を選んでください。"]
      expect(problems(result, "Bass")).to eq ["選んだ人はBaの候補ではありません（「曲G」のDrの候補です）。Baの候補から選び直してください。"]
      expect(session_rows(result).select { |row| row[0].start_with?("曲F") }.map { |row| row.values_at(1, 2) })
        .to eq [["要調整（候補：ドラム1・ドラム2）", "要調整（候補：ベース1・ベース2）"]] * 2
    end

    it "編集中に取り消されたエントリーを検出する。候補が1人になった曲は調整不要になり、その指定は使わない" do
      choices = { target.id.to_s => { "Drums" => { mode: "single", first: id("ドラム2") },
                                      "Bass" => { mode: "single", first: id("ベース2") } } }
      JoinPartCustomer.joins(:join_part).find_by!(customer: people["ベース2"], join_parts: { song_id: target.id }).destroy!
      FactoryBot.create(:join_part, song: target, join_part_name: "Drums").tap do |join_part|
        JoinPartCustomer.create!(join_part: join_part, customer: people["ドラム4"])
      end
      JoinPartCustomer.joins(:join_part).find_by!(customer: people["ドラム2"], join_parts: { song_id: target.id }).destroy!
      result = schedule(members: choices)

      expect(problems(result, "Drums")).to eq ["選んだ人は今Drにエントリーしていません（編集中に取り消された可能性があります）。候補から選び直してください。"]
      expect(result.members.adjust_groups(target.id).map(&:key)).to eq ["Drums"]
      expect(result.members).to be_stale_choices
      expect(session_rows(result).find { |row| row[0].start_with?("曲F") }[2]).to eq "ベース1"
    end
  end

  it "重複エントリーがないイベントは従来どおり(担当行・要調整なし、1曲1枠)" do
    plain = song("曲H", "Vocal" => ["ボーカル"], "Drums" => ["ドラム"], "Bass" => ["ベース"])
    result = schedule

    expect(result.members).not_to be_any
    expect(session_rows(result)).to eq [["曲H", "ドラム", "ベース", ""]]
    expect(result.summary_lines.map(&:first)).not_to include("演奏メンバー")
    expect(result.order_tokens).to eq ["s#{plain.id}"]
  end

  describe "おまかせ順" do
    it "各回に採用したDrで連続を数える(2回目に交代したDrは前の曲のDrの連続を切る)" do
      songs = (1..5).map { |n| song("連続#{n}", "Vocal" => ["ボーカル"], "Drums" => ["ドラムX"], "Bass" => ["ベース"]) }
      target = song("交代曲", "Vocal" => ["ボーカル"], "Drums" => %w[ドラムX ドラムY], "Bass" => ["ベース"])
      tail = song("最後の曲", "Vocal" => ["ボーカル"], "Drums" => ["ドラムX"], "Bass" => ["ベース"])
      choices = { target.id.to_s => { "Drums" => { mode: "double", first: id("ドラムY"), second: id("ドラムX") } } }
      result = schedule(members: choices, break_count: 0)

      drummers = result.table_rows.select { |cells| cells[4] == "セッション" }.map { |cells| [cells[5].lines.first.chomp, cells[6]] }
      # ドラムXの5曲の後に、ドラムYの1回目を挟んでから、ドラムXの2回目・最後の曲。
      expect(drummers.first(7)).to eq [
        *songs.map { |record| [record.song_name, "ドラムX"] }, ["交代曲（1回目）", "ドラムY"], ["交代曲（2回目）", "ドラムX"]
      ]
      expect(drummers.last).to eq [tail.song_name, "ドラムX"]
      expect(result).not_to be_warnings
    end
  end

  describe Events::TimeScheduleSettings do
    it "採用結果は to_params・with・fingerprint に含まれ、不正な値と空の選択は捨てる" do
      value = settings(members: { "12" => { "Drums" => { mode: "double", first: "3", second: "4" },
                                            "Bass" => { mode: "", first: "", second: "" },
                                            "Vocal" => { mode: "bogus", first: "x1" } },
                                  "abc" => { "Drums" => { mode: "single", first: "1" } } })

      expect(value.members).to eq(12 => { "Drums" => { "mode" => "double", "first" => 3, "second" => 4 } })
      expect(value.to_params[:members]).to eq("12" => { "Drums" => { "mode" => "double", "first" => "3", "second" => "4" } })
      expect(value.with(break_count: 2).members).to eq value.members
      expect(value.fingerprint).not_to eq settings.fingerprint
    end
  end
end
