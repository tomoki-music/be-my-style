require "rails_helper"

RSpec.describe Events::TimeSchedule do
  let(:event) do
    # イベントは曲が1曲以上必要なので、factory の既定曲は作成後に消して各テストの曲だけにする。
    FactoryBot.create(:event, :event_with_songs, event_name: "冬のライブセッション",
                                                 event_start_time: Time.zone.local(2030, 1, 12, 17, 0),
                                                 event_end_time: Time.zone.local(2030, 1, 12, 22, 0),
                                                 event_entry_deadline: Time.zone.local(2030, 1, 5, 18, 0))
                .tap { |record| record.songs.each(&:destroy!) }
  end
  let(:now) { Time.zone.local(2030, 1, 1, 12, 0) }
  # バンドの担当者は開催コミュニティのメンバーである必要があるので、作った人は全員コミュニティに入れる。
  let(:people) do
    Hash.new do |hash, name|
      hash[name] = FactoryBot.create(:customer, name: name).tap do |customer|
        CommunityCustomer.find_or_create_by!(customer: customer, community: event.community)
      end
    end
  end
  let(:position) { [0] }

  # 担当者が全員埋まったセッション曲(成立)。drum: nil で Drパートなしの曲。
  def session_song(name, drum: nil, bass: nil, recruiting: nil)
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    { "Vocal" => "ボーカル", "Drums" => drum, "Bass" => bass }.each do |part, person|
      next if person.nil?

      join_part = FactoryBot.create(:join_part, song: song, join_part_name: part)
      JoinPartCustomer.create!(join_part: join_part, customer: people[person])
    end
    FactoryBot.create(:join_part, song: song, join_part_name: recruiting) if recruiting
    song
  end

  def band(name, drum: nil, bass: nil, songs: [])
    created = songs.map { |title| FactoryBot.create(:song, event: event, song_name: title, position: position[0] += 1) }
    event.event_bands.create!(name: name, selected_song_ids: created.map(&:id)).tap do |record|
      record.members.create!(part_name: "Drums", customer: people[drum]) if drum
      record.members.create!(part_name: "Bass", customer: people[bass]) if bass
    end
  end

  def settings(**overrides)
    bands = event.event_bands.order(:id).to_a
    params = Events::TimeScheduleSettings::DEFAULTS.merge(start_time: "17:00", end_time: "22:00").merge(overrides)
    Events::TimeScheduleSettings.from_params(event, bands, params).tap { |value| expect(value.errors).to eq [] }
  end

  def schedule(**overrides)
    described_class.new(event.reload, settings(**overrides), now: now)
  end

  # 進行表の [区分, 内容の1行目] だけを並べる。
  def outline(result)
    result.table_rows.map { |cells| [cells[4], cells[5].lines.first.chomp] }
  end

  describe "17:00〜22:00 のサンプル(成立セッション曲・曲ありバンド・曲未登録バンド・未成立曲)" do
    before do
      session_song("S1", drum: "田中", bass: "鈴木")
      session_song("S2", drum: "佐藤", bass: "高橋")
      session_song("S3", drum: "田中", bass: "高橋")
      session_song("S4", drum: "田中", bass: "鈴木")
      session_song("S5", drum: "田中", bass: "高橋")
      session_song("S6", drum: "田中", bass: "鈴木")
      session_song("S7", drum: "田中", bass: "鈴木")
      session_song("未成立曲", drum: "佐藤", bass: "高橋", recruiting: "Guitar")
      session_song("S9", drum: "佐藤", bass: "高橋")
      session_song("アコースティック", bass: "鈴木")
      band("ブルーノーツ", drum: "田中", bass: "高橋", songs: %w[B曲1 B曲2 B曲3])
      band("夜明けバンド", drum: "佐藤", bass: "鈴木")
    end

    it "ドラム→ベース→元の曲順で並べ、時刻を準備から積み上げる。未成立曲は入れず、未登録バンドも1枠とる" do
      result = schedule(break_count: 1, band_overrides: { event.event_bands.find_by!(name: "ブルーノーツ").id => 40 })

      expect(outline(result)).to eq [
        ["準備", "準備・リハーサル"],
        # 田中さん: 同じベースの鈴木さんの曲を先に続け(S1→S4→S6→S7)、5曲目のS3の後は休憩(5曲続いた位置)。
        ["セッション", "S1"], ["セッション", "S4"], ["セッション", "S6"], ["セッション", "S7"], ["セッション", "S3"],
        ["休憩", "休憩"],
        # 佐藤さんへ交代(ベースはS3と同じ高橋さんが続く)→ 元の田中さんへ戻る。
        ["セッション", "S2"], ["セッション", "S9"],
        ["セッション", "S5"],
        ["転換", "転換（セッション → ブルーノーツ）"],
        ["バンド", "🎸 ブルーノーツ"],
        ["転換", "転換（ブルーノーツ → セッション）"],
        ["セッション", "アコースティック"],
        ["転換", "転換（セッション → 夜明けバンド）"],
        ["バンド", "🎸 夜明けバンド"],
        ["片付け", "片付け"]
      ]
      rows = result.table_rows
      expect(rows.map { |cells| cells[5] }.join).not_to include("未成立曲")
      expect(rows[0][1..3]).to eq %w[17:00 17:15 15]
      expect(rows[1][1..3]).to eq %w[17:15 17:23 8]
      band_row = rows.detect { |cells| cells[5].start_with?("🎸 ブルーノーツ") }
      expect(band_row[3]).to eq "40"
      expect(band_row[5]).to eq "🎸 ブルーノーツ\n1. B曲1\n2. B曲2\n3. B曲3"
      expect(band_row.values_at(9, 8)).to eq %w[田中 高橋]
      unregistered = rows.detect { |cells| cells[5].start_with?("🎸 夜明けバンド") }
      expect(unregistered[3]).to eq "30"
      expect(unregistered[-1]).to eq "出演曲未登録"

      # 時刻は前の行の終了から隙間なく続き、合計=各行の分の和。
      timed = rows.reject { |cells| cells[1].empty? }
      timed.each_cons(2) { |before, after| expect(after[1]).to eq before[2] }
      # 準備15 + セッション9曲×8 + バンド40+30 + 転換3回×10 + 休憩10 + 片付け15 = 212分
      expect(result.total_minutes).to eq 212
      expect(result.summary_lines.to_h).to include(
        "利用可能時間" => "17:00〜22:00　300分（5時間）",
        "所要時間" => "212分（3時間32分）",
        "終了予定" => "20:32",
        "余り／超過" => "余り88分"
      )
      expect(result.summary_lines.to_h["内訳"]).to eq "準備15分／バンド2組（持ち時間は個別設定あり）／セッション9曲×8分／転換3回×10分／休憩1回×10分／片付け15分"
      expect(result).not_to be_warnings
    end

    it "休憩は同じドラマーが5曲続いた位置を優先し、複数回は時間が均等になる位置に置く" do
      one = schedule(break_count: 1)
      after_five = outline(one).index(["セッション", "S3"]) + 1
      # S3 の後(田中さん5曲目の直後)は佐藤さんへ交代するので必須ではないが、5曲続いた位置として優先する。
      expect(outline(one)[after_five]).to eq ["休憩", "休憩"]
      expect(one.table_rows[after_five][-1]).to eq ""

      three = schedule(break_count: 3)
      expect(three.placed_break_count).to eq 3
      expect(three.table_rows.each_cons(2).none? { |a, b| a[4] == "休憩" && b[4] == "休憩" }).to be true
      expect(three.total_minutes).to eq one.total_minutes + 20
    end

    it "休憩0回でも作成でき、余り／超過は増減した時間をそのまま示す(演奏は省かず持ち時間も縮めない)" do
      zero = schedule(break_count: 0)
      expect(zero.placed_break_count).to eq 0
      expect(zero.total_minutes).to eq 192 # 30分バンド2組の時は 準備15+72+60+30+15

      exact = schedule(break_count: 0, end_time: "20:12")
      expect(exact.remaining_label).to eq "ぴったり（余り0分）"
      expect(exact.summary_lines.to_h["終了予定"]).to eq "20:12"

      over = schedule(break_count: 0, end_time: "19:57")
      expect(over.remaining_label).to eq "15分超過"
      expect(over.table_rows.size).to eq zero.table_rows.size
      expect(over.table_rows.last[2]).to eq "20:12"
    end

    it "転換はバンドとセッション・バンド同士が切り替わる箇所に1回ずつで、セッションが続く箇所には入れない" do
      result = schedule(break_count: 0)
      kinds = result.rows.map(&:kind)
      switches = kinds.select { |kind| %i[session band].include?(kind) }.each_cons(2).count { |a, b| a == :band || b == :band }
      expect(result.changeover_count).to eq switches
      expect(result.changeover_count).to eq 3

      no_changeover = schedule(break_count: 0, changeover_minutes: 0)
      expect(no_changeover.changeover_count).to eq 0
      expect(no_changeover.total_minutes).to eq result.total_minutes - 30
    end

    it "同じ設定なら毎回同じ結果で、イベントの曲順・開始時刻は書き換えない" do
      expect do
        expect(schedule.table_rows).to eq schedule.table_rows
      end.not_to(change { event.songs.reload.map { |song| [song.id, song.position, song.performance_start_time] } })
    end
  end

  describe "ドラマーの連続" do
    it "バンドをまたいで連続数を引き継ぎ、必要な休憩をバンドの後に入れる。回数が足りないと要確認を出す" do
      session_song("A1", drum: "田中")
      session_song("A2", drum: "田中")
      session_song("A3", drum: "田中")
      band("田中バンド", drum: "田中", songs: %w[T1 T2])
      session_song("A4", drum: "田中")

      with_break = schedule(break_count: 1)
      expect(outline(with_break).map(&:last)).to eq ["準備・リハーサル", "A1", "A2", "A3", "転換（セッション → 田中バンド）",
                                                      "🎸 田中バンド", "休憩", "転換（田中バンド → セッション）", "A4", "片付け"]
      expect(with_break.table_rows.detect { |cells| cells[4] == "休憩" }[-1]).to eq "ドラム：田中さんの連続を区切る休憩"
      expect(with_break).not_to be_warnings

      without = schedule(break_count: 0)
      notice = without.table_rows.detect { |cells| cells[4] == "要確認" }
      expect(notice[5]).to eq "ここで休憩が必要です（ドラム：田中さんが6曲以上続きます）。休憩回数を増やして再計算してください。"
      expect(notice[1..3]).to eq ["", "", ""]
      expect(without).to be_warnings
      expect(without.total_minutes).to eq with_break.total_minutes - 10
    end

    it "バンド単独で同じドラマーが6曲以上なら、バンドを分けずに要確認と表示する" do
      band("長いバンド", drum: "田中", songs: (1..6).map { |n| "L#{n}" })

      result = schedule(break_count: 0)
      band_row = result.table_rows.detect { |cells| cells[4] == "バンド" }
      expect(band_row[5].lines.size).to eq 7
      expect(band_row[-1]).to eq "要確認：バンド内でドラム（田中）が6曲以上続きます。バンドを分けるか曲を見直してください。"
      expect(result).to be_warnings
    end

    it "置ける区切りより休憩回数が多いときは、入れられなかった回数を要確認で示す" do
      session_song("A1", drum: "田中")
      session_song("B1", drum: "佐藤")

      result = schedule(break_count: 3)
      expect(result.placed_break_count).to eq 1
      expect(result.table_rows.map { |cells| cells[5] }).to include(
        "休憩3回のうち2回は、置ける出演枠の区切りが足りないため入れていません。休憩回数を見直して再計算してください。"
      )
    end
  end
end
