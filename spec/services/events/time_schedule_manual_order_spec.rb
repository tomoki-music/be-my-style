require "rails_helper"

# 「出演順を編集」で主催者が決めた順番(settings.order)での進行表。おまかせ順は spec/services/events/time_schedule_spec.rb。
RSpec.describe Events::TimeSchedule, "出演順の指定" do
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

  def session_song(name, drum: nil, bass: "ベース", recruiting: nil, target: event)
    song = FactoryBot.create(:song, event: target, song_name: name, position: position[0] += 1)
    { "Vocal" => "ボーカル", "Drums" => drum, "Bass" => bass }.each do |part, person|
      next if person.nil?

      JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
    end
    FactoryBot.create(:join_part, song: song, join_part_name: recruiting) if recruiting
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

  def outline(result)
    result.table_rows.map { |cells| [cells[1], cells[4], cells[5].lines.first.chomp] }
  end

  def token(record)
    record.is_a?(EventBand) ? "b#{record.id}" : "s#{record.id}"
  end

  describe "バンドA・バンドB・セッション曲1・2(休憩0回・転換10分)" do
    let!(:band_a) { band("バンドA", drum: "ドラムA", songs: %w[A曲1 A曲2]) }
    let!(:band_b) { band("バンドB", drum: "ドラムB", songs: %w[B曲1]) }
    let!(:song1) { session_song("曲1", drum: "ドラムC") }
    let!(:song2) { session_song("曲2", drum: "ドラムC") }
    let(:common) { { break_count: 0, changeover_minutes: 10, band_overrides: { band_a.id.to_s => "40" } } }

    it "「A → B → 曲1 → 曲2」は転換2回、「A → 曲1 → B → 曲2」は転換3回で終了予定が10分遅い。バンド内の曲順と個別の持ち時間は保つ" do
      grouped = schedule_for(settings(**common, order: [band_a, band_b, song1, song2].map { |r| token(r) }.join(",")))
      mixed = schedule_for(settings(**common, order: [band_a, song1, band_b, song2].map { |r| token(r) }.join(",")))

      expect(outline(grouped)).to eq [
        ["17:00", "準備", "準備・リハーサル"],
        ["17:15", "バンド", "🎸 バンドA"],
        ["17:55", "転換", "転換（バンドA → バンドB）"],
        ["18:05", "バンド", "🎸 バンドB"],
        ["18:35", "転換", "転換（バンドB → セッション）"],
        ["18:45", "セッション", "曲1"],
        ["18:53", "セッション", "曲2"],
        ["19:01", "片付け", "片付け"]
      ]
      expect(outline(mixed)).to eq [
        ["17:00", "準備", "準備・リハーサル"],
        ["17:15", "バンド", "🎸 バンドA"],
        ["17:55", "転換", "転換（バンドA → セッション）"],
        ["18:05", "セッション", "曲1"],
        ["18:13", "転換", "転換（セッション → バンドB）"],
        ["18:23", "バンド", "🎸 バンドB"],
        ["18:53", "転換", "転換（バンドB → セッション）"],
        ["19:03", "セッション", "曲2"],
        ["19:11", "片付け", "片付け"]
      ]
      expect([grouped.changeover_count, described_class.format_time(grouped.planned_end)]).to eq [2, "19:16"]
      expect([mixed.changeover_count, described_class.format_time(mixed.planned_end)]).to eq [3, "19:26"]
      expect(mixed.planned_end - grouped.planned_end).to eq 10
      band_a_row = mixed.table_rows.find { |cells| cells[5].start_with?("🎸 バンドA") }
      expect([band_a_row[3], band_a_row[5]]).to eq ["40", "🎸 バンドA\n1. A曲1\n2. A曲2"]
      expect(mixed.summary_lines.to_h).to include("出演順" => "主催者が指定した順番",
                                                 "内訳" => a_string_including("転換3回×10分", "休憩0回×10分"))
      expect(mixed.minute_coefficients).to include(changeover_minutes: 3, band_minutes: 1, session_song_minutes: 2)
    end

    it "指定が無ければおまかせ順。初期の一覧(slots)と default_order はおまかせ順で、イベントの曲順は書き換えない" do
      auto = schedule_for(settings(**common))
      expect(auto.manual_order?).to be false
      expect(auto.summary_lines.map(&:first)).not_to include("出演順")
      expect(auto.slots.map(&:token)).to eq auto.default_order
      expect(auto.slots.map(&:token)).to match_array([band_a, band_b, song1, song2].map { |r| token(r) })
      expect(auto.slots.find { |slot| slot.token == token(band_a) }.to_h).to include(kind: :band, title: "🎸 バンドA", detail: "2曲・40分")
      expect(auto.slots.find { |slot| slot.token == token(song1) }.to_h).to include(kind: :session, title: "曲1", detail: "セッション・ドラム：ドラムC")

      positions = event.songs.order(:id).pluck(:id, :position)
      manual = schedule_for(settings(**common, order: [song2, band_b, song1, band_a].map { |r| token(r) }.join(",")))
      expect(manual.slots.map(&:token)).to eq [song2, band_b, song1, band_a].map { |r| token(r) }
      expect(manual.default_order).to eq auto.default_order
      expect(event.songs.order(:id).pluck(:id, :position)).to eq positions
    end

    it "出演曲未登録のバンドも1枠として好きな位置へ動かせる" do
      empty = band("未登録バンド")
      result = schedule_for(settings(**common, order: [empty, song1, band_a, song2, band_b].map { |r| token(r) }.join(",")))
      expect(outline(result).map(&:last)).to eq ["準備・リハーサル", "🎸 未登録バンド", "転換（未登録バンド → セッション）", "曲1",
                                                 "転換（セッション → バンドA）", "🎸 バンドA", "転換（バンドA → セッション）", "曲2",
                                                 "転換（セッション → バンドB）", "🎸 バンドB", "片付け"]
      expect(result.table_rows[1][-1]).to eq Events::TimeSchedule::UNREGISTERED_LABEL
    end

    it "持ち時間の調整案は手動順の実際の転換回数を使い、案の設定も同じ出演順を引き継ぐ" do
      mixed = settings(**common, end_time: "19:00", order: [band_a, song1, band_b, song2].map { |r| token(r) }.join(","))
      adjustments = Events::TimeScheduleAdjustments.new(event.reload, mixed)
      expect(adjustments.over_minutes).to eq 26
      changeover = adjustments.plans.flat_map(&:changes).find { |change| change.field == :changeover_minutes }
      expect(changeover.count).to eq 3
      adjustments.plans.each do |plan|
        expect(plan.settings.order).to eq mixed.order
        recomputed = schedule_for(plan.settings)
        expect([recomputed.planned_end, recomputed.remaining_label, recomputed.changeover_count])
          .to eq [plan.schedule.planned_end, plan.schedule.remaining_label, 3]
        expect(recomputed.slots.map(&:token)).to eq mixed.order
      end
    end

    describe "今の出演枠と一致しない指定" do
      def mismatch_for(order)
        schedule_for(settings(**common, order: order.join(",")))
      rescue Events::TimeSchedule::OrderMismatch => e
        e
      end

      let(:all) { [band_a, band_b, song1, song2].map { |r| token(r) } }

      it "重複・欠落・別イベントの曲・成立していない曲・存在しない枠は、進行表を作らずに理由と合わせた順番を返す" do
        error = mismatch_for([all[0], all[2], all[0], all[1], all[3]])
        expect(error).to be_a(Events::TimeSchedule::OrderMismatch)
        expect(error.problems).to eq ["同じ出演枠が2回以上指定されています：🎸 バンドA"]
        expect(error.reconciled_order).to eq [all[0], all[2], all[1], all[3]]

        error = mismatch_for([all[3], all[0], all[1]])
        expect(error.problems).to eq ["指定した出演順に入っていない出演枠があります：曲1"]
        expect(error.reconciled_order).to eq [all[3], all[0], all[1], all[2]]

        other_event = FactoryBot.create(:event, :event_with_songs, community: event.community)
        unestablished = session_song("未成立曲", drum: "ドラムC", recruiting: "Guitar")
        error = mismatch_for(all + ["s#{other_event.songs.first.id}", token(unestablished), "b999999", "x1"])
        expect(error.problems).to eq ["今のイベントの出演枠ではない項目が4件あります（削除された・成立しなくなった・別のイベントの枠など）。"]
        expect(error.reconciled_order).to eq all
      end

      it "編集している間にバンドが増えた・曲が消えたときも、枠を落としたまま進行表を作らない" do
        order = all.join(",")
        value = settings(**common, order: order)
        band("後から追加バンド")
        song2.destroy!
        expect { schedule_for(value) }.to raise_error(Events::TimeSchedule::OrderMismatch) { |error|
          expect(error.problems).to contain_exactly(
            "今のイベントの出演枠ではない項目が1件あります（削除された・成立しなくなった・別のイベントの枠など）。",
            "指定した出演順に入っていない出演枠があります：🎸 後から追加バンド"
          )
          expect(error.reconciled_order.first(3)).to eq all.first(3)
        }
      end
    end
  end

  describe "ドラムの連続" do
    let(:drummer_songs) { (1..6).map { |n| session_song("連続#{n}", drum: "ドラムX") } }
    let(:other) { session_song("交代曲", drum: "ドラムY") }
    let(:order) { [*drummer_songs, other].map { |r| token(r) }.join(",") }

    it "6曲続く並びは、指定済みの休憩を6曲目の前に置いて区切る。出演順は指定どおり" do
      result = schedule_for(settings(break_count: 1, order: order))
      expect(outline(result).map(&:last)).to eq ["準備・リハーサル", "連続1", "連続2", "連続3", "連続4", "連続5", "休憩", "連続6", "交代曲", "片付け"]
      break_row = result.table_rows.find { |cells| cells[4] == "休憩" }
      expect(break_row[-1]).to eq "ドラム：ドラムXさんの連続を区切る休憩"
      expect(result.warning_count).to eq 0
    end

    it "休憩を置けないときは、出演順を変えずに該当箇所へ「要確認」と理由を出す" do
      result = schedule_for(settings(break_count: 0, order: order))
      expect(outline(result).map(&:last)).to eq ["準備・リハーサル", "連続1", "連続2", "連続3", "連続4", "連続5",
                                                 "ここで休憩が必要です（ドラム：ドラムXさんが6曲以上続きます）。休憩回数を増やすか、出演順を見直して再計算してください。",
                                                 "連続6", "交代曲", "片付け"]
      expect(result.rows.find { |row| row.kind == :notice }).to be_warning
      expect(result.warning_count).to eq 1
    end

    it "バンド内で6曲以上続くときは、どこに置いてもバンドの行に「要確認」を出す" do
      long = band("ロングバンド", drum: "ドラムX", songs: (1..6).map { |n| "ロング#{n}" })
      result = schedule_for(settings(break_count: 1, order: [other, long].map { |r| token(r) }.join(",")))
      band_row = result.table_rows.find { |cells| cells[5].start_with?("🎸 ロングバンド") }
      expect(band_row[-1]).to start_with("要確認：バンド内でドラム（ドラムX）が6曲以上続きます。")
    end
  end

  describe Events::TimeScheduleSettings do
    it "出演順は to_params・with・fingerprint に含まれ、order: nil でおまかせ順に戻る" do
      band_a = band("バンドA")
      song = session_song("曲1", drum: "ドラムC")
      value = settings(order: "#{token(song)}, #{token(band_a)}")
      expect(value.order).to eq [token(song), token(band_a)]
      expect(value.to_params[:order]).to eq "#{token(song)},#{token(band_a)}"
      expect(value.with(band_minutes: 40).order).to eq value.order
      expect(value.fingerprint).not_to eq settings.fingerprint
      expect(value.with(order: nil).manual_order?).to be false
      expect(value.with(order: nil).to_params).not_to have_key(:order)
    end
  end
end
