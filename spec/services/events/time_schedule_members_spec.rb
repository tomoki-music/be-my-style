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
    Events::TimeSchedule.new(event.reload, settings(**options), now: now)
  end

  def id(name)
    people[name].id.to_s
  end

  # プレビュー・Excelと同じ table_rows のうち、担当行(「担当：Vo A・B（2人）／Dr C」)がある調整した曲から、
  # 人ごとの { 曲名 => 演奏回数 } を数え直す。曲名がテスト内で重複しない前提。
  def performed_from_rows(result)
    tally = Hash.new { |hash, name| hash[name] = Hash.new(0) }
    result.table_rows.select { |cells| cells[4] == "セッション" && cells[5].include?("\n担当：") }.each do |cells|
      title, assignment = cells[5].split("\n担当：", 2)
      names = assignment.split("／").flat_map { |part| part.sub(/\A\S+ /, "").sub(/（[^）]*）\z/, "").split("・") }
      names.reject { |name| name.start_with?(Events::TimeScheduleMembers::PENDING) }.uniq.each do |name|
        tally[name][title.sub(/（\d回目）\z/, "")] += 1
      end
    end
    tally
  end

  # 人別一覧の同じ範囲(調整した曲)の { 名前 => { 曲名 => 演奏回数 } }。
  def performed_in_overview(result, overview)
    adjusted = result.members.adjustable_songs
    overview.people.each_with_object({}) do |person, hash|
      songs = person.entries.select { |entry| adjusted.include?(entry.song.id) && entry.appearances.any? }
      hash[person.name] = songs.to_h { |entry| [entry.song.song_name, entry.appearances.size] } if songs.any?
    end
  end

  # セッション行の [内容, ドラム, ベース, メモ]。
  def session_rows(result)
    result.table_rows.select { |cells| cells[4] == "セッション" }.map { |cells| [cells[5], cells[9], cells[8], cells[-1]] }
  end

  describe "1. Dr候補3人から1人を採用" do
    let!(:target) { song("曲A", "Vocal" => ["ボーカル"], "Drums" => %w[ドラム1 ドラム2 ドラム3], "Bass" => ["ベース"]) }

    it "選ぶ前は要調整で、候補を採用済みとしては載せない" do
      result = schedule

      expect(session_rows(result)).to eq [[
        "曲A\n担当：Vo ボーカル／Ba ベース／Dr 要調整（候補：ドラム1・ドラム2・ドラム3）",
        "要調整（候補：ドラム1・ドラム2・ドラム3）", "ベース",
        "要調整：Drの担当者を「出演順・メンバー」で選んでください。"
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
    end

    it "Baだけ交代でDrを1人に絞ると、Drは両方の回を担当する" do
      choices = { target.id.to_s => { "Bass" => { mode: "double", first: id("ベース1"), second: id("ベース2") },
                                      "Drums" => { mode: "single", first: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map(&:first)).to eq [
        "曲B（1回目）\n担当：Vo ボーカル／Ba ベース1／Dr ドラム1（両方の回を担当）",
        "曲B（2回目）\n担当：Vo ボーカル／Ba ベース2／Dr ドラム1（両方の回を担当）"
      ]
    end

    it "2回目が未選択なら、2枠のうち2回目のBaは要調整のまま" do
      choices = { target.id.to_s => { "Bass" => { mode: "double", first: id("ベース1") },
                                      "Drums" => { mode: "single", first: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map { |row| row.values_at(2, 3) }).to eq [
        ["ベース1", ""],
        ["要調整（候補：ベース1・ベース2）", "要調整：Baの担当者を「出演順・メンバー」で選んでください。"]
      ]
    end
  end

  describe "3. ツイン" do
    let!(:target) do
      song("曲C", "Vocal" => %w[ボーカル1 ボーカル2], "Guitar" => %w[ギター1 ギター2], "Bass" => %w[ベース1 ベース2],
                  "Drums" => ["ドラム"])
    end

    it "#297 のツイン指定(twin)も読み込め、Vo・Gtは1枠に2人が載る(並びはエントリー順)" do
      choices = { target.id.to_s => { "Vocal" => { mode: "twin", first: id("ボーカル1"), second: id("ボーカル2") },
                                      "Guitar" => { mode: "twin", first: id("ギター2"), second: id("ギター1") },
                                      "Bass" => { mode: "single", first: id("ベース2") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map(&:first)).to eq [
        "曲C\n担当：Vo ボーカル1・ボーカル2（ツイン）／Gt ギター1・ギター2（ツイン）／Ba ベース2／Dr ドラム"
      ]
      expect(result.minute_coefficients[:session_song_minutes]).to eq 1
    end

    it "Baの同時複数採用(ツイン・チェック式)はサーバー側で受け付けず、理由を出して要調整にする" do
      choices = { target.id.to_s => { "Bass" => { mode: "twin", first: id("ベース1"), second: id("ベース2") } } }
      result = schedule(members: choices)
      bass = result.members.adjust_groups(target.id).find { |group| group.key == "Bass" }

      expect(bass.problems).to eq ["Baは同じ回に複数人を採用できません（Baは各回1人まで。同じ回に複数人を採用できるのはVo・Gtだけです）。"]
      together = schedule(members: { target.id.to_s => { "Bass" => { mode: "together", picks: [id("ベース1"), id("ベース2")] } } })
      expect(together.members.adjust_groups(target.id).find { |group| group.key == "Bass" }.problems).to eq bass.problems
      expect(session_rows(result).first[2]).to eq "要調整（候補：ベース1・ベース2）"
      expect(session_rows(result).first[3]).to include("Vo・Gt・Baの担当者を「出演順・メンバー」で選び直してください。")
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

    it "① 未編集なら調整欄に出しつつ、初期値は2人とも同じ回に出演(ツイン・8分)" do
      result = schedule(session_song_minutes: 8)

      expect(result.members.adjustable_songs).to eq [target.id]
      expect(guitar(result).effective_choice).to eq("mode" => "together", "picks" => [people["ギター1"].id, people["ギター2"].id])
      expect(guitar(result)).not_to be_customized
      expect(session_rows(result)).to eq [[
        "二本ギター曲\n担当：Vo ボーカル／Gt ギター1・ギター2（ツイン）／Ba ベース／Dr ドラム", "ドラム", "ベース", ""
      ]]
      expect(session_minutes(result)).to eq 8
      expect(result.members.pending_count).to eq 0
      expect(result).not_to be_warnings
    end

    it "初期値と同じ内容が送られても未編集として扱う(チェック式・#297 のツイン指定のどちらでも)" do
      [{ mode: "together", picks: [id("ギター2"), id("ギター1")] }, { mode: "twin", first: id("ギター1"), second: id("ギター2") }].each do |choice|
        result = schedule(members: { target.id.to_s => { "Guitar" => choice } })

        expect(guitar(result)).not_to be_customized
      end
    end

    it "② 1人に絞ると、選んだ人だけで1回(8分)" do
      choices = { target.id.to_s => { "Guitar" => { mode: "together", picks: [id("ギター2")] } } }
      result = schedule(session_song_minutes: 8, members: choices)

      expect(session_rows(result)).to eq [["二本ギター曲\n担当：Vo ボーカル／Gt ギター2／Ba ベース／Dr ドラム", "ドラム", "ベース", ""]]
      expect(session_minutes(result)).to eq 8
      expect(guitar(result)).to be_customized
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

      expect(group.effective_choice).to eq("mode" => "together", "picks" => %w[ギター1 ギター2 ギター3].map { |name| people[name].id })
      expect(session_rows(result).find { |row| row[0].start_with?("三本ギター曲") }[0])
        .to eq "三本ギター曲\n担当：Vo ボーカル／Gt ギター1・ギター2・ギター3（3人）／Dr ドラム"

      changed = schedule(members: { trio.id.to_s => { "Guitar" => { mode: "twin", first: id("ギター3"), second: id("ギター1") } } })
      expect(session_rows(changed).find { |row| row[0].start_with?("三本ギター曲") }[0])
        .to include("Gt ギター1・ギター3（ツイン）")
    end

    it "#297 の「全員で1回演奏」(all)は、候補全員を同じ回に採用する指定として読み込む" do
      crowded = song("混雑曲", "Guitar" => [%w[ギター1 ギター2 ギター3]], "Drums" => ["ドラム"])
      result = schedule(members: { crowded.id.to_s => { "Guitar" => { mode: "all" } } })
      group = result.members.groups(crowded.id).find { |candidate| candidate.key == "Guitar" }

      expect(group.problems).to eq []
      expect(group.assigned(1).map(&:name)).to eq %w[ギター1 ギター2 ギター3]
    end

    it "Ba・Drは募集枠が足りていても各回1人まで(選ぶまで要調整)" do
      basses = song("二本ベース曲", "Bass" => [["ベース1"], ["ベース2"]], "Drums" => ["ドラム"])
      result = schedule
      group = result.members.groups(basses.id).find { |candidate| candidate.key == "Bass" }

      expect(group).not_to be_keeps_all_by_default
      expect(group).to be_pending
    end
  end

  describe "3-3. Vo候補4人から同じ回に出演する人を選ぶ(1曲8分)" do
    let!(:target) do
      song("四人ボーカル曲", "Vocal" => %w[ボーカル1 ボーカル2 ボーカル3 ボーカル4], "Bass" => ["ベース"], "Drums" => %w[ドラム1 ドラム2])
    end
    let(:vocals) { %w[ボーカル1 ボーカル2 ボーカル3 ボーカル4] }

    def vocal_choice(names, drums: { mode: "single", first: id("ドラム1") })
      { target.id.to_s => { "Vocal" => { mode: "together", picks: names.map { |name| id(name) } }, "Drums" => drums } }
    end

    def session_minutes(result)
      result.rows.select { |row| row.kind == :session }.sum(&:minutes)
    end

    it "選ぶ前は要調整。3人→4人→1人と選び直しても1枠8分で、選んだ人だけが載る" do
      expect(session_rows(schedule).first[0]).to include("Vo 要調整（候補：ボーカル1・ボーカル2・ボーカル3・ボーカル4）")

      [[%w[ボーカル1 ボーカル3 ボーカル4], "Vo ボーカル1・ボーカル3・ボーカル4（3人）"],
       [vocals, "Vo ボーカル1・ボーカル2・ボーカル3・ボーカル4（4人）"],
       [%w[ボーカル2], "Vo ボーカル2／"]].each do |names, line|
        result = schedule(session_song_minutes: 8, members: vocal_choice(names))

        expect(session_rows(result).map(&:first)).to eq ["四人ボーカル曲\n担当：#{line}#{'／' unless line.end_with?('／')}Ba ベース／Dr ドラム1"]
        expect(session_minutes(result)).to eq 8
        expect(result.members.pending_count).to eq 0
      end
    end

    it "Vo3人が同時出演し、Dr2人が交代すると計2枠・16分。両方の回にVo3人、Drは各回1人" do
      choices = vocal_choice(%w[ボーカル1 ボーカル2 ボーカル3], drums: { mode: "double", first: id("ドラム1"), second: id("ドラム2") })
      result = schedule(session_song_minutes: 8, members: choices)

      expect(session_rows(result).map { |row| row.values_at(0, 1) }).to eq [
        ["四人ボーカル曲（1回目）\n担当：Vo ボーカル1・ボーカル2・ボーカル3（3人）／Ba ベース／Dr ドラム1", "ドラム1"],
        ["四人ボーカル曲（2回目）\n担当：Vo ボーカル1・ボーカル2・ボーカル3（3人）／Ba ベース／Dr ドラム2", "ドラム2"]
      ]
      expect(session_minutes(result)).to eq 16

      overview = Events::TimeScheduleOverview.new(result.members)
      counts = overview.people.to_h { |person| [person.name, [person.entry_count, person.appearance_count]] }
      expect(counts).to include("ボーカル1" => [1, 2], "ボーカル2" => [1, 2], "ボーカル3" => [1, 2], "ボーカル4" => [1, 0],
                                "ドラム1" => [1, 1], "ドラム2" => [1, 1], "ベース" => [1, 2])
      # Voは同じ曲を2回とも担当しても出演1曲（2回）、交代したDrは各1曲（1回）。
      labels = overview.people.to_h { |person| [person.name, Events::TimeScheduleOverview.counts_label(person)] }
      expect(labels).to include("ボーカル1" => "エントリー1曲 → 出演1曲（2回）", "ボーカル4" => "エントリー1曲 → 出演0曲",
                                "ドラム1" => "エントリー1曲 → 出演1曲（1回）", "ドラム2" => "エントリー1曲 → 出演1曲（1回）")
      expect(performed_from_rows(result)).to eq performed_in_overview(result, overview)
      expect(performed_from_rows(result).slice("ボーカル1", "ドラム1")).to eq("ボーカル1" => { "四人ボーカル曲" => 2 }, "ドラム1" => { "四人ボーカル曲" => 1 })
      expect(overview.song_rows.map { |row| [row.title, row.parts.map { |part| [part.label, part.names] }] }).to eq [
        ["四人ボーカル曲（1回目）", [["Vo", "ボーカル1・ボーカル2・ボーカル3"], %w[Ba ベース], %w[Dr ドラム1]]],
        ["四人ボーカル曲（2回目）", [["Vo", "ボーカル1・ボーカル2・ボーカル3"], %w[Ba ベース], %w[Dr ドラム2]]]
      ]
    end

    it "候補外の人・同じ人の二重指定はサーバー側で受け付けない" do
      outsider = song("別の曲", "Vocal" => ["よその人"], "Drums" => ["ドラム1"])
      dup = schedule(members: vocal_choice(%w[ボーカル1 ボーカル1]))
      other = schedule(members: vocal_choice(%w[ボーカル1 よその人]))
      vocal = ->(result) { result.members.groups(target.id).find { |group| group.key == "Vocal" } }

      expect(vocal.call(dup).problems).to eq ["Voに同じ人を2回指定しています。別の人を選んでください。"]
      expect(vocal.call(other).problems)
        .to eq ["選んだ人はVoの候補ではありません（「#{outsider.song_name}」のVoの候補です）。Voの候補から選び直してください。"]
      expect(session_rows(other).find { |row| row[0].start_with?("四人ボーカル曲") }[0]).to include("Vo 要調整")
    end
  end

  describe Events::TimeScheduleOverview do
    it "エントリーは曲単位・出演は演奏回単位で数え、未成立の曲・バンド出演を分ける。表示名だけの出演者は会員とまとめない" do
      main = song("曲X", "Vocal" => %w[ボーカル1 ボーカル2], "Guitar" => %w[ボーカル1], "Drums" => %w[ドラム1 ドラム2])
      plain = song("曲Y", "Vocal" => %w[ボーカル2], "Drums" => %w[ドラム1])
      unestablished = FactoryBot.create(:song, event: event, song_name: "未成立曲", position: position[0] += 1)
      FactoryBot.create(:join_part, song: unestablished, join_part_name: "Vocal").tap do |join_part|
        JoinPartCustomer.create!(join_part: join_part, customer: people["ボーカル1"])
      end
      FactoryBot.create(:join_part, song: unestablished, join_part_name: "Bass") # 募集中のままなので成立しない
      group = band("バンドA", drum: "ドラム1", songs: %w[A曲1])
      group.members.create!(part_name: "Vocal", display_name: "ボーカル2")
      choices = { main.id.to_s => { "Vocal" => { mode: "together", picks: [id("ボーカル1")] },
                                    "Drums" => { mode: "double", first: id("ドラム1"), second: id("ドラム2") } } }
      result = schedule(members: choices)
      overview = Events::TimeScheduleOverview.new(result.members, bands: event.event_bands.includes(members: :customer).to_a)
      person = ->(name) { overview.people.find { |candidate| candidate.name == name } }

      # ボーカル1: 曲XのVo・Gt(1曲)＋未成立曲 = 2曲。曲Xの1回目・2回目にVoとGtで載る = 2回(同じ回の2パートは1回)。
      expect([person.call("ボーカル1").entry_count, person.call("ボーカル1").appearance_count]).to eq [2, 2]
      expect(person.call("ボーカル1").performing_song_count).to eq 1 # 2パート・2回でも曲Xの1曲
      expect(person.call("ボーカル1").entries.map { |entry| [entry.song.song_name, entry.part_labels, entry.established, entry.appearances] })
        .to eq [["曲X", %w[Vo Gt], true, [[1, 2, %w[Vo Gt]], [2, 2, %w[Vo Gt]]]], ["未成立曲", %w[Vo], false, []]]
      # ボーカル2: 曲Xは未採用(0回)、曲Yで1回。バンドの表示名「ボーカル2」は会員のボーカル2とは数えない。
      expect([person.call("ボーカル2").entry_count, person.call("ボーカル2").appearance_count, person.call("ボーカル2").band_count]).to eq [2, 1, 0]
      expect(described_class.counts_label(person.call("ドラム1"))).to eq "エントリー2曲 → 出演2曲（2回）・バンド1"
      expect(described_class.counts_label(person.call("ボーカル1"))).to eq "エントリー2曲 → 出演1曲（2回）"
      expect(person.call("ドラム1").bands).to eq [["バンドA", ["Dr"]]]
      expect(overview.people.map(&:name)).not_to include(nil)
      expect(overview.song_rows.map(&:title)).to eq ["曲X（1回目）", "曲X（2回目）", "曲Y"]
      expect(plain.reload.established?(now: now)).to be true
    end

    it "白日をAさんからBさんに替えると、エントリーは4曲・3曲のまま、出演は3曲・1曲から2曲ずつになる" do
      hakujitsu = song("白日", "Vocal" => %w[Aさん Bさん], "Bass" => ["ベース"])
      song("曲2", "Vocal" => %w[Aさん])
      song("曲3", "Vocal" => %w[Aさん])
      song("曲4", "Vocal" => %w[ボーカル], "Drums" => %w[Aさん ドラム1])
      song("曲5", "Guitar" => %w[Bさん])
      drums = song("曲6", "Vocal" => %w[ボーカル], "Drums" => %w[Bさん ドラム2])
      fixed = { drums.id.to_s => { "Drums" => { mode: "single", first: id("ドラム2") } } }
      fixed[event.songs.find_by!(song_name: "曲4").id.to_s] = { "Drums" => { mode: "single", first: id("ドラム1") } }
      counts = lambda do |vocal|
        result = schedule(members: fixed.merge(hakujitsu.id.to_s => { "Vocal" => { mode: "together", picks: [id(vocal)] } }))
        overview = Events::TimeScheduleOverview.new(result.members)
        people = overview.people.index_by(&:name)
        expect(result.members.pending_count).to eq 0
        expect(performed_from_rows(result)).to eq performed_in_overview(result, overview)
        %w[Aさん Bさん].map { |name| described_class.counts_label(people[name]) }
      end

      expect(counts.call("Aさん")).to eq ["エントリー4曲 → 出演3曲（3回）", "エントリー3曲 → 出演1曲（1回）"]
      expect(counts.call("Bさん")).to eq ["エントリー4曲 → 出演2曲（2回）", "エントリー3曲 → 出演2曲（2回）"]
      expect(JoinPartCustomer.where(join_part: hakujitsu.join_parts).map { |record| record.customer.name }).to match_array %w[Aさん Bさん ベース]
    end

    it "別々に登録された同名曲は別の曲として数え、未選択・要調整の候補は出演に数えない" do
      song("同名曲", "Vocal" => %w[Aさん])
      song("同名曲", "Vocal" => %w[Aさん])
      song("曲Z", "Drums" => %w[Aさん ドラム1], "Bass" => ["ベース"])
      overview = Events::TimeScheduleOverview.new(schedule.members)
      person = overview.people.find { |candidate| candidate.name == "Aさん" }

      expect([person.entry_count, person.performing_song_count, person.appearance_count]).to eq [3, 2, 2]
      expect(described_class.counts_label(overview.people.find { |candidate| candidate.name == "ドラム1" }))
        .to eq "エントリー1曲 → 出演0曲"
    end

    it "未確定の候補は曲別で「要調整」、人別で「要調整あり」と区別する" do
      target = song("曲Z", "Drums" => %w[ドラム1 ドラム2], "Bass" => ["ベース"])
      overview = Events::TimeScheduleOverview.new(schedule.members)

      expect(overview.song_rows.first.parts.map { |part| [part.label, part.names, part.state] }).to eq [
        ["Ba", "ベース", :assigned], ["Dr", "要調整（候補：ドラム1・ドラム2）", :pending]
      ]
      expect(overview.song_rows.first).to be_pending
      entry = overview.people.find { |person| person.name == "ドラム1" }.entries.first
      expect([entry.appearances, entry.pending]).to eq [[], true]
      expect(target.id).to eq overview.song_rows.first.song.id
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
      expect(result.table_rows.select { |cells| %w[セッション バンド].include?(cells[4]) }.map { |cells| [cells[5].lines.first.chomp, cells[9]] }).to eq [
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
        expect(plan.schedule.table_rows.find { |cells| cells[5].start_with?("曲D（2回目）") }[9]).to eq "ドラム2"
      end
    end
  end

  describe "選び直しが要る指定" do
    let!(:target) { song("曲F", "Vocal" => ["ボーカル"], "Drums" => %w[ドラム1 ドラム2], "Bass" => %w[ベース1 ベース2]) }
    let!(:other) { song("曲G", "Vocal" => ["ボーカル"], "Drums" => ["ドラム3"], "Bass" => ["ベース"]) }

    def problems(result, key)
      result.members.adjust_groups(target.id).find { |group| group.key == key }.problems
    end

    it "別の曲・別のパートの候補を、曲・パートごとに示す。2回演奏で両方の回に同じDrを選ぶと、その人が両方の回を担当する" do
      choices = { target.id.to_s => { "_rounds" => 2, "Drums" => { mode: "double", first: id("ドラム1"), second: id("ドラム1") },
                                      "Bass" => { mode: "single", first: id("ドラム3") } } }
      result = schedule(members: choices)

      expect(problems(result, "Drums")).to eq []
      expect(problems(result, "Bass")).to eq ["選んだ人はBaの候補ではありません（「曲G」のDrの候補です）。Baの候補から選び直してください。"]
      expect(session_rows(result).select { |row| row[0].start_with?("曲F") }.map { |row| row.values_at(1, 2) })
        .to eq [["ドラム1", "要調整（候補：ベース1・ベース2）"]] * 2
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

      drummers = result.table_rows.select { |cells| cells[4] == "セッション" }.map { |cells| [cells[5].lines.first.chomp, cells[9]] }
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

    it "チェック式の選択(picks)は数字だけ受け取り、to_params で配列のまま引き継ぐ" do
      value = settings(members: { "12" => { "Vocal" => { mode: "together", picks: ["3", "x", "4", "3"] } } })

      expect(value.members).to eq(12 => { "Vocal" => { "mode" => "together", "picks" => [3, 4, 3] } })
      expect(value.to_params[:members]).to eq("12" => { "Vocal" => { "mode" => "together", "picks" => %w[3 4 3] } })
      expect(Rack::Utils.parse_nested_query(value.to_params.to_query).dig("members", "12", "Vocal", "picks")).to eq %w[3 4 3]
    end

    it "曲の演奏回数(_rounds)は 1・2 だけ、2回目の選択(picks2)も数字だけ受け取って引き継ぐ" do
      value = settings(members: { "12" => { "_rounds" => "2", "Vocal" => { mode: "double", picks: %w[3 4], picks2: %w[4 y] } },
                                  "13" => { "_rounds" => "3" } })

      expect(value.members).to eq(12 => { "_rounds" => 2, "Vocal" => { "mode" => "double", "picks" => [3, 4], "picks2" => [4] } })
      expect(value.to_params[:members]).to eq("12" => { "_rounds" => "2", "Vocal" => { "mode" => "double", "picks" => %w[3 4], "picks2" => %w[4] } })
      expect(value.with(break_count: 1).members).to eq value.members
    end
  end

  describe "「出演順・メンバー」の交代で2回演奏(_rounds)と回ごとの選択" do
    let!(:target) do
      song("曲K", "Vocal" => ["ボーカル"], "Guitar" => [["ギター1"], ["ギター2"]], "Drums" => %w[ドラム1 ドラム2])
    end

    def group(result, key)
      result.members.groups(target.id).find { |candidate| candidate.key == key }
    end

    it "_rounds=2 だけで2枠になり、Drは選ぶまで両方の回が要調整。Gtの初期選択(2人とも)は両方の回に引き継ぐ" do
      result = schedule(members: { target.id.to_s => { "_rounds" => "2" } })

      expect(session_rows(result).map { |row| row.values_at(0, 1, 3) }).to eq [
        ["曲K（1回目）\n担当：Vo ボーカル／Gt ギター1・ギター2（ツイン）／Dr 要調整（候補：ドラム1・ドラム2）", "要調整（候補：ドラム1・ドラム2）",
         "要調整：Drの担当者を「出演順・メンバー」で選んでください。"],
        ["曲K（2回目）\n担当：Vo ボーカル／Gt ギター1・ギター2（ツイン）／Dr 要調整（候補：ドラム1・ドラム2）", "要調整（候補：ドラム1・ドラム2）",
         "要調整：Drの担当者を「出演順・メンバー」で選んでください。"]
      ]
      expect(group(result, "Guitar").selected_ids(2)).to eq [people["ギター1"].id, people["ギター2"].id]
      expect(group(result, "Drums").selected_ids(1)).to eq []
    end

    it "Gt2人を両方採用し、Drを回ごとに交代すると、両方の回にGt2人・各回のDrが載る" do
      choices = { target.id.to_s => { "_rounds" => "2", "Guitar" => { mode: "double", picks: [id("ギター1"), id("ギター2")], picks2: [id("ギター2"), id("ギター1")] },
                                      "Drums" => { mode: "double", first: id("ドラム2"), second: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map { |row| row.values_at(0, 1) }).to eq [
        ["曲K（1回目）\n担当：Vo ボーカル／Gt ギター1・ギター2（ツイン）／Dr ドラム2", "ドラム2"],
        ["曲K（2回目）\n担当：Vo ボーカル／Gt ギター1・ギター2（ツイン）／Dr ドラム1", "ドラム1"]
      ]
      expect(group(result, "Guitar").effective_choice).to eq("mode" => "together", "picks" => [people["ギター1"].id, people["ギター2"].id])
      expect(result.members.pending_count).to eq 0
    end

    it "Vo・Gtは回ごとに別の人数を選べる(1回目は2人、2回目は1人)" do
      choices = { target.id.to_s => { "_rounds" => "2", "Guitar" => { mode: "double", picks: [id("ギター1"), id("ギター2")], picks2: [id("ギター2")] },
                                      "Drums" => { mode: "single", first: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map(&:first)).to eq [
        "曲K（1回目）\n担当：Vo ボーカル／Gt ギター1・ギター2（ツイン）／Dr ドラム1（両方の回を担当）",
        "曲K（2回目）\n担当：Vo ボーカル／Gt ギター2／Dr ドラム1（両方の回を担当）"
      ]
    end

    it "1回演奏に戻す(_rounds=1)と、回ごとの選択は1回目の担当だけを使って1枠に戻す" do
      choices = { target.id.to_s => { "_rounds" => "1", "Guitar" => { mode: "double", picks: [id("ギター2")], picks2: [id("ギター1")] },
                                      "Drums" => { mode: "double", first: id("ドラム2"), second: id("ドラム1") } } }
      result = schedule(members: choices)

      expect(session_rows(result).map { |row| row.values_at(0, 1) }).to eq [["曲K\n担当：Vo ボーカル／Gt ギター2／Dr ドラム2", "ドラム2"]]
    end

    it "1回演奏で何も選んでいないパート(mode だけ)は要調整のまま、勝手に採用しない" do
      result = schedule(members: { target.id.to_s => { "_rounds" => "1", "Drums" => { mode: "single" } } })

      expect(group(result, "Drums")).to be_pending
      expect(group(result, "Drums").selected_ids(1)).to eq []
      expect(session_rows(result).first[1]).to eq "要調整（候補：ドラム1・ドラム2）"
    end
  end
end
