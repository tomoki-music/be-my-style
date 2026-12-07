require "rails_helper"

# 「出演順を編集」で主催者が休憩の位置を決めた場合(settings.breaks)の進行表。
RSpec.describe Events::TimeSchedule, "休憩の位置の指定" do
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

  def session_song(name, drum: nil, parts: {})
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    { "Vocal" => ["ボーカル"], "Drums" => Array(drum) }.merge(parts).each do |part, names|
      names.each do |person|
        JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
      end
    end
    song
  end

  def band(name, drum: nil, songs: [])
    created = songs.map { |title| FactoryBot.create(:song, event: event, song_name: title, position: position[0] += 1) }
    event.event_bands.create!(name: name, selected_song_ids: created.map(&:id)).tap do |record|
      record.members.create!(part_name: "Drums", customer: people[drum]) if drum
    end
  end

  def settings(**overrides)
    bands = event.event_bands.order(:id).to_a
    params = Events::TimeScheduleSettings::DEFAULTS.merge(start_time: "17:00", end_time: "22:00").merge(overrides)
    Events::TimeScheduleSettings.from_params(event, bands, params).tap { |value| expect(value.errors).to eq [] }
  end

  def schedule_for(value)
    described_class.new(event.reload, value, now: now)
  end

  def token(record)
    record.is_a?(EventBand) ? "b#{record.id}" : "s#{record.id}"
  end

  # [開始, 区分, 内容の1行目, メモ]
  def outline(result)
    result.table_rows.map { |cells| [cells[1], cells[4], cells[5].lines.first.to_s.chomp, cells[-1]] }
  end

  def totals(result)
    [result.changeover_count, result.placed_break_count, result.total_minutes, described_class.format_time(result.planned_end)]
  end

  describe "同じDrのセッション6曲＋別のDrの曲(休憩10分×1回・セッション8分・転換10分)" do
    let!(:songs) { (1..6).map { |number| session_song("D曲#{number}", drum: "ドラムD") } }
    let!(:other) { session_song("別ドラム曲", drum: "ドラムE") }
    # 3ケースとも同じ出演順(D曲1〜6 → 別ドラム曲)にして、休憩だけを動かす。
    let(:order) { [*songs, other].map { |record| token(record) }.join(",") }

    def with_break_after(record)
      schedule_for(settings(order: order, breaks: token(record)))
    end

    it "5曲目の後・2曲目の後は警告なし、6曲すべてを休憩より前にすると6曲目の前に「要確認」。3ケースとも転換回数・合計・終了予定は同じ" do
      after_fifth = with_break_after(songs[4])
      after_second = with_break_after(songs[1])
      after_sixth = with_break_after(songs[5])

      expect(outline(after_fifth)).to eq [
        ["17:00", "準備", "準備・リハーサル", ""],
        ["17:15", "セッション", "D曲1", ""], ["17:23", "セッション", "D曲2", ""], ["17:31", "セッション", "D曲3", ""],
        ["17:39", "セッション", "D曲4", ""], ["17:47", "セッション", "D曲5", ""],
        ["17:55", "休憩", "休憩", "主催者が指定した位置"],
        ["18:05", "セッション", "D曲6", ""], ["18:13", "セッション", "別ドラム曲", ""],
        ["18:21", "片付け", "片付け", ""]
      ]
      expect(after_fifth.warnings?).to be false

      expect(outline(after_second).map { |row| row[1..2] }).to eq [
        %w[準備 準備・リハーサル], %w[セッション D曲1], %w[セッション D曲2], %w[休憩 休憩], %w[セッション D曲3],
        %w[セッション D曲4], %w[セッション D曲5], %w[セッション D曲6], %w[セッション 別ドラム曲], %w[片付け 片付け]
      ]
      expect(after_second.warnings?).to be false

      rows = outline(after_sixth)
      notice_index = rows.index { |row| row[1] == "要確認" }
      expect(rows[notice_index - 1][2]).to eq "D曲5"
      expect(rows[notice_index + 1][2]).to eq "D曲6"
      expect(rows[notice_index][2]).to eq "ここで休憩が必要です（ドラム：ドラムDさんが6曲以上続きます）。休憩の位置・回数か出演順を見直して再計算してください。"
      expect(rows[notice_index + 2][1..2]).to eq %w[休憩 休憩]
      expect(rows[notice_index + 3][2]).to eq "別ドラム曲"
      expect(after_sixth.warning_count).to eq 1

      expect([after_fifth, after_second, after_sixth].map { |result| totals(result) }.uniq).to eq [[0, 1, 96, "18:36"]]
      expect(after_fifth.summary_lines.to_h["休憩の位置"]).to eq "主催者が指定した位置"
    end

    it "休憩の指定が無い(旧URL)・全部おまかせ位置なら従来の自動配置(同じDrが5曲続いた後)" do
      auto = schedule_for(settings(order: order))
      all_auto = schedule_for(settings(order: order, breaks: "*"))

      expect(outline(auto)).to eq outline(all_auto)
      expect(outline(auto).map { |row| row[2] }).to eq %w[準備・リハーサル D曲1 D曲2 D曲3 D曲4 D曲5 休憩 D曲6 別ドラム曲 片付け]
      expect(auto.manual_breaks?).to be false
      expect(auto.summary_lines.to_h).not_to have_key("休憩の位置")
      expect(auto.break_tokens).to eq ["*"]
    end

    it "出演順を入れ替えると、休憩は直前の出演枠についていく" do
      moved = [songs[0], songs[1], other, *songs[2..]].map { |record| token(record) }.join(",")
      result = schedule_for(settings(order: moved, breaks: token(songs[1])))

      expect(outline(result).map { |row| row[2] }).to eq %w[準備・リハーサル D曲1 D曲2 休憩 別ドラム曲 D曲3 D曲4 D曲5 D曲6 片付け]
      expect(result.break_tokens).to eq [token(songs[1])]
    end
  end

  describe "休憩0回・複数回" do
    let!(:songs) { (1..5).map { |number| session_song("曲#{number}", drum: "ドラム#{number}") } }
    let(:order) { songs.map { |record| token(record) }.join(",") }

    it "休憩0回なら指定は使わず、外したことを知らせる" do
      result = schedule_for(settings(order: order, break_count: 0, breaks: token(songs[1])))

      expect(result.placed_break_count).to eq 0
      expect(result.break_notices).to eq ["休憩回数より多く位置を指定していたため、後ろの1回分の指定を外しました。"]
      expect(result.summary_lines.to_h).not_to have_key("休憩の位置")
    end

    it "2回のうち1回だけ動かすと、もう1回はおまかせ位置。動かした休憩は個別に保ち、どちらも出演枠の間" do
      result = schedule_for(settings(order: order, break_count: 2, breaks: "#{token(songs[0])},*"))
      kinds = outline(result).map { |row| row[2] }

      expect(kinds.first(3)).to eq %w[準備・リハーサル 曲1 休憩]
      expect(kinds.count("休憩")).to eq 2
      expect(result.manual_break_count).to eq 1
      expect(result.break_tokens.first).to eq token(songs[0])
      expect(result.break_tokens.last).to eq "*"
      expect(result.summary_lines.to_h["休憩の位置"]).to eq "休憩2回のうち1回は主催者が指定した位置（残りはおまかせ位置）"
      expect(result.break_notices).to eq []
    end

    it "2回とも動かせる。合計・終了予定は自動配置と同じ" do
      manual = schedule_for(settings(order: order, break_count: 2, breaks: "#{token(songs[0])},#{token(songs[3])}"))
      auto = schedule_for(settings(order: order, break_count: 2))

      expect(outline(manual).map { |row| row[2] }).to eq %w[準備・リハーサル 曲1 休憩 曲2 曲3 曲4 休憩 曲5 片付け]
      expect(totals(manual)).to eq totals(auto)
    end

    it "休憩回数を増やした分はおまかせ位置に置き、減らした分は後ろの指定から外す" do
      increased = schedule_for(settings(order: order, break_count: 2, breaks: token(songs[3])))
      decreased = schedule_for(settings(order: order, break_count: 1, breaks: "#{token(songs[0])},#{token(songs[3])}"))

      expect(increased.placed_break_count).to eq 2
      expect(increased.manual_break_count).to eq 1
      expect(increased.break_notices).to eq ["休憩回数を増やした分（1回）は、おまかせ位置に置きました。"]
      expect(outline(decreased).map { |row| row[2] }).to eq %w[準備・リハーサル 曲1 休憩 曲2 曲3 曲4 曲5 片付け]
      expect(decreased.break_notices).to eq ["休憩回数より多く位置を指定していたため、後ろの1回分の指定を外しました。"]
    end

    it "置けない位置(最後の出演枠の後・同じ区切りに重ねた・出演枠の間に無い・無くなった枠)はおまかせ位置に置き直し、行と一覧で分かる" do
      result = schedule_for(settings(order: order, break_count: 4,
                                     breaks: "#{token(songs[4])},#{token(songs[1])},#{token(songs[1])},-"))

      expect(result.placed_break_count).to eq 4
      expect(result.manual_break_count).to eq 1
      expect(result.break_notices).to eq [
        "出演枠と出演枠の間に無かった休憩1回は、おまかせ位置に置き直しました。",
        "最後の出演枠の後に置いた休憩1回は、おまかせ位置に置き直しました。",
        "同じ区切りに重ねた休憩1回は、おまかせ位置に置き直しました。"
      ]
      notes = result.table_rows.select { |cells| cells[4] == "休憩" }.map(&:last)
      expect(notes.count("指定した位置に置けなかったため、おまかせ位置に置き直した休憩")).to eq 3
      expect(notes.count("主催者が指定した位置")).to eq 1
      expect(result.order_rows.select(&:break?).map { |row| [row.manual, row.relocated] }.count([false, true])).to eq 3

      missing = schedule_for(settings(order: order, breaks: "s999999"))
      expect(missing.break_notices).to eq ["直前の出演枠が今の進行表に無い休憩（成立しなくなった曲・削除されたバンドなど）1回は、おまかせ位置に置き直しました。"]
      expect(missing.placed_break_count).to eq 1
    end
  end

  describe "バンドとセッションの境目" do
    let!(:band_a) { band("バンドA", drum: "ドラムA", songs: %w[A曲1 A曲2]) }
    let!(:song1) { session_song("曲1", drum: "ドラムC") }
    let!(:song2) { session_song("曲2", drum: "ドラムC") }
    let(:order) { [band_a, song1, song2].map { |record| token(record) }.join(",") }

    it "バンドの後に置くと「休憩 → 転換」の順。セッションの間へ動かしても転換回数・終了予定は同じ" do
      at_boundary = schedule_for(settings(order: order, breaks: token(band_a)))
      between_sessions = schedule_for(settings(order: order, breaks: token(song1)))

      expect(outline(at_boundary).map { |row| row[1] }).to eq %w[準備 バンド 休憩 転換 セッション セッション 片付け]
      expect(outline(between_sessions).map { |row| row[1] }).to eq %w[準備 バンド 転換 セッション 休憩 セッション 片付け]
      expect(totals(at_boundary)).to eq totals(between_sessions)
      expect(totals(at_boundary).first).to eq 1
    end
  end

  describe "2回演奏の曲" do
    let!(:song) { session_song("交代曲", drum: %w[ドラム1 ドラム2]) }
    let!(:after) { session_song("後の曲", drum: "ドラム3") }
    let(:double) { { song.id.to_s => { "Drums" => { "mode" => "double", "first" => people["ドラム1"].id.to_s, "second" => people["ドラム2"].id.to_s } } } }

    it "1回目と2回目の間に置ける" do
      result = schedule_for(settings(members: double, order: "s#{song.id}-1,s#{song.id}-2,s#{after.id}", breaks: "s#{song.id}-1"))

      expect(outline(result).map { |row| row[2] }).to eq %w[準備・リハーサル 交代曲（1回目） 休憩 交代曲（2回目） 後の曲 片付け]
      expect(result.break_notices).to eq []
    end

    it "1回演奏の曲の後に置いた休憩は、2回演奏にするとその曲の最後の回の後に移り、直したことを知らせる" do
      result = schedule_for(settings(members: double, breaks: "s#{song.id}"))

      expect(result.break_tokens).to eq ["s#{song.id}-2"]
      expect(result.break_notices).to eq ["演奏回数を変えた曲に合わせて、休憩の位置を直しました（その曲の最後の回の後に置いています）。"]
    end
  end

  describe "時間の調整案" do
    let!(:songs) { (1..4).map { |number| session_song("曲#{number}", drum: "ドラム#{number}") } }

    it "調整案は休憩の位置を引き継ぎ、設定の要約も休憩の位置で変わる" do
      base = settings(end_time: "17:40", breaks: token(songs[0]))
      plans = Events::TimeScheduleAdjustments.new(event.reload, base).plans.reject(&:reserve?)

      expect(plans).not_to be_empty
      plans.each do |plan|
        expect(plan.settings.breaks).to eq [token(songs[0])]
        expect(plan.schedule.break_tokens).to eq [token(songs[0])]
      end
      expect(base.fingerprint).not_to eq settings(end_time: "17:40", breaks: token(songs[1])).fingerprint
      expect(base.with(breaks: nil).to_params).not_to have_key(:breaks)
    end
  end
end
