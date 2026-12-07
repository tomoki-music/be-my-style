require "rails_helper"

# 進行表・Excelの担当の列(Vo・Gt・Ba・Dr・Key・その他)。
RSpec.describe Events::TimeSchedule, "担当の列" do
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

  # parts: { パート名 => [名前...] }。名前の配列が空なら募集中の枠だけ作る。
  def session_song(name, parts)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    parts.each do |part, names|
      if names.empty?
        FactoryBot.create(:join_part, song: song, join_part_name: part)
        next
      end
      join_part = FactoryBot.create(:join_part, song: song, join_part_name: part)
      names.each { |person| JoinPartCustomer.create!(join_part: join_part, customer: people[person]) }
    end
    song
  end

  def settings(**overrides)
    bands = event.event_bands.order(:id).to_a
    params = Events::TimeScheduleSettings::DEFAULTS.merge(start_time: "17:00", end_time: "22:00").merge(overrides)
    Events::TimeScheduleSettings.from_params(event, bands, params).tap { |value| expect(value.errors).to eq [] }
  end

  def schedule_for(value = settings)
    described_class.new(event.reload, value, now: now)
  end

  # 内容の1行目 => { 見出し => 担当 }
  def parts_by_title(result)
    headers = result.headers
    result.table_rows.to_h do |cells|
      [cells[5].lines.first.chomp, headers.zip(cells).to_h.slice(*result.part_columns.map(&:last))]
    end
  end

  it "調整不要の曲もVo・Gtの名前が載り、Key・その他がいなければ列を出さない。準備・片付けの行は空欄" do
    session_song("普通の曲", "Vocal" => ["佐藤"], "Guitar" => ["鈴木"], "Bass" => ["高橋"], "Drums" => ["田中"])
    result = schedule_for(settings(break_count: 0))

    expect(result.headers).to eq %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr 要確認・メモ]
    expect(parts_by_title(result)).to eq(
      "準備・リハーサル" => { "Vo" => "", "Gt" => "", "Ba" => "", "Dr" => "" },
      "普通の曲" => { "Vo" => "佐藤", "Gt" => "鈴木", "Ba" => "高橋", "Dr" => "田中" },
      "片付け" => { "Vo" => "", "Gt" => "", "Ba" => "", "Dr" => "" }
    )
    expect(result.table_rows.find { |cells| cells[5] == "普通の曲" }.size).to eq result.headers.size
    expect(result.table_rows.find { |cells| cells[5] == "普通の曲" }[5]).not_to include("担当：")
  end

  it "Vo3人が両方の回に出演し、Dr2人が交代する例。各回の担当が分かれ、Vo3人は改行で同じセルに並ぶ。「担当：」の行と同じ人" do
    song = session_song("三声曲", "Vocal" => %w[ボーカル1 ボーカル2 ボーカル3 ボーカル4], "Drums" => %w[ドラム1 ドラム2], "Bass" => ["ベース"])
    vocal_ids = %w[ボーカル1 ボーカル2 ボーカル3].map { |name| people[name].id.to_s }
    members = { song.id.to_s => {
      "Vocal" => { "mode" => "together", "picks" => vocal_ids },
      "Drums" => { "mode" => "double", "first" => people["ドラム1"].id.to_s, "second" => people["ドラム2"].id.to_s }
    } }
    result = schedule_for(settings(members: members))
    parts = parts_by_title(result)

    expect(parts["三声曲（1回目）"]).to eq("Vo" => "ボーカル1\nボーカル2\nボーカル3", "Gt" => "—", "Ba" => "ベース", "Dr" => "ドラム1")
    expect(parts["三声曲（2回目）"]).to eq("Vo" => "ボーカル1\nボーカル2\nボーカル3", "Gt" => "—", "Ba" => "ベース", "Dr" => "ドラム2")
    first_title = result.table_rows.find { |cells| cells[5].start_with?("三声曲（1回目）") }[5]
    expect(first_title.lines.last).to eq "担当：Vo ボーカル1・ボーカル2・ボーカル3（3人）／Ba ベース／Dr ドラム1"
  end

  context "締め切り後(Key・その他の空きがあっても成立)" do
    let(:now) { Time.zone.local(2030, 1, 6, 12, 0) }

    it "Key・その他は担当者か要調整の候補がいるときだけ列を出す。楽器名の登録がある「その他」は「楽器名：名前」、未確定は「要調整」" do
      session_song("鍵盤曲", "Vocal" => ["佐藤"], "Keyboard" => %w[鍵盤1 鍵盤2], "Other" => ["パーカス"], "サックス" => %w[サックス1])
      session_song("募集曲", "Vocal" => ["佐藤"], "Guitar" => ["鈴木"], "Bass" => ["高橋"], "Drums" => ["田中"], "Keyboard" => [])
      result = schedule_for

      expect(result.headers).to eq %w[No. 開始 終了 分 区分 内容 Vo Gt Ba Dr Key その他 要確認・メモ]
      parts = parts_by_title(result)
      expect(parts["鍵盤曲"]).to eq("Vo" => "佐藤", "Gt" => "—", "Ba" => "—", "Dr" => "—", "Key" => "要調整（候補：鍵盤1・鍵盤2）",
                                   "その他" => "パーカス\nサックス：サックス1")
      expect(parts["募集曲"]).to include("Vo" => "佐藤", "Gt" => "鈴木", "Key" => "募集中", "その他" => "—")
      row = result.rows.find { |candidate| candidate.title.start_with?("鍵盤曲") }
      expect(result.part_cell(row, result.headers.index("Key")).state).to eq :pending
      expect(result.part_cell(row, result.headers.index("Vo")).state).to eq :assigned
    end

    it "Keyが募集中だけならKeyの列は出さない" do
      session_song("募集曲", "Vocal" => ["佐藤"], "Guitar" => ["鈴木"], "Bass" => ["高橋"], "Drums" => ["田中"], "Keyboard" => [])

      expect(schedule_for.table_rows.map { |cells| cells[5] }).to include("募集曲")
      expect(schedule_for.headers).not_to include("Key")
    end
  end

  it "バンドは登録済みの固定メンバーをパート別に載せる(出演曲未登録のバンドも)。表示名だけの出演者も載せる" do
    band_song = FactoryBot.create(:song, event: event, song_name: "バンド曲", position: position[0] += 1)
    band = event.event_bands.create!(name: "固定バンド", selected_song_ids: [band_song.id])
    band.members.create!(part_name: "Vocal", customer: people["バンドVo"])
    band.members.create!(part_name: "Keyboard", display_name: "ゲスト鍵盤")
    band.members.create!(part_name: "Drums", customer: people["バンドDr"])
    empty = event.event_bands.create!(name: "曲なしバンド")
    empty.members.create!(part_name: "Bass", customer: people["曲なしBa"])
    empty.members.create!(part_name: "Other", display_name: "ゲスト管楽器")
    result = schedule_for

    expect(result.headers).to include("Key", "その他")
    parts = parts_by_title(result)
    expect(parts["🎸 固定バンド"]).to eq("Vo" => "バンドVo", "Gt" => "—", "Ba" => "—", "Dr" => "バンドDr", "Key" => "ゲスト鍵盤", "その他" => "—")
    expect(parts["🎸 曲なしバンド"]).to eq("Vo" => "—", "Gt" => "—", "Ba" => "曲なしBa", "Dr" => "—", "Key" => "—", "その他" => "ゲスト管楽器")
    expect(parts["転換（固定バンド → 曲なしバンド）"].values.uniq).to eq [""]
  end

  it "休憩を動かし出演順を入れ替えても、担当はその曲・演奏回についていく" do
    a = session_song("曲A", "Vocal" => ["ボーカルA"], "Drums" => ["ドラムA"])
    b = session_song("曲B", "Vocal" => ["ボーカルB"], "Drums" => ["ドラムB"])
    c = session_song("曲C", "Vocal" => ["ボーカルC"], "Drums" => ["ドラムC"])
    base = parts_by_title(schedule_for).slice("曲A", "曲B", "曲C")
    moved = schedule_for(settings(order: "s#{c.id},s#{a.id},s#{b.id}", breaks: "s#{c.id}"))

    expect(moved.table_rows.map { |cells| cells[5] }).to eq %w[準備・リハーサル 曲C 休憩 曲A 曲B 片付け]
    expect(parts_by_title(moved).slice("曲A", "曲B", "曲C")).to eq base
    expect(parts_by_title(moved)["休憩"].values.uniq).to eq [""]
  end
end
