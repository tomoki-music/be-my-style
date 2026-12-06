require "rails_helper"

RSpec.describe Events::TimeScheduleAdjustments do
  let(:event) do
    FactoryBot.create(:event, :event_with_songs, event_start_time: Time.zone.local(2030, 1, 12, 17, 0),
                                                 event_end_time: Time.zone.local(2030, 1, 12, 22, 0),
                                                 event_entry_deadline: Time.zone.local(2030, 1, 5, 18, 0))
                .tap { |record| record.songs.each(&:destroy!) }
  end
  let(:people) do
    Hash.new do |hash, name|
      hash[name] = FactoryBot.create(:customer, name: name).tap do |customer|
        CommunityCustomer.find_or_create_by!(customer: customer, community: event.community)
      end
    end
  end
  let(:position) { [0] }

  def session_song(name, drum:, bass: "ベース")
    song = FactoryBot.create(:song, event: event, song_name: name, position: position[0] += 1)
    { "Vocal" => "ボーカル", "Drums" => drum, "Bass" => bass }.each do |part, person|
      JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: song, join_part_name: part), customer: people[person])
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
    Events::TimeSchedule.new(event.reload, value)
  end

  # 17:00〜22:00、共通バンド4組×40分＋個別1組×30分、セッション12曲×8分、準備30分、転換5回×10分、休憩1回×10分、片付け30分。
  describe "106分超過の例" do
    let(:solo) { event.event_bands.find_by!(name: "個別30分バンド") }
    let(:base) do
      settings(band_minutes: 40, session_song_minutes: 8, prep_minutes: 30, changeover_minutes: 10, break_minutes: 10,
               break_count: 1, cleanup_minutes: 30, band_overrides: { solo.id.to_s => "30" })
    end

    before do
      12.times { |index| session_song("セッション#{index + 1}", drum: index.even? ? "ドラムA" : "ドラムB") }
      %w[バンド1 バンド2 バンド3 バンド4 個別30分バンド].each { |name| band(name) }
    end

    it "現在は406分・23:46終了・106分超過。共通30分+セッション7分で354分、さらに転換5分で329分(個別30分は二重に短縮しない)" do
      current = schedule_for(base)
      expect([current.total_minutes, Events::TimeSchedule.format_time(current.planned_end), current.remaining_label])
        .to eq [406, "23:46", "106分超過"]
      expect(current.minute_coefficients).to include(band_minutes: 4, session_song_minutes: 12, changeover_minutes: 5, break_minutes: 1)

      step1 = schedule_for(base.with(band_minutes: 30, session_song_minutes: 7))
      expect([step1.total_minutes, Events::TimeSchedule.format_time(step1.planned_end), step1.remaining_label])
        .to eq [354, "22:54", "54分超過"]
      expect(step1.rows.find { |row| row.kind == :band && row.title.include?("個別30分バンド") }.minutes).to eq 30

      step2 = schedule_for(base.with(band_minutes: 30, session_song_minutes: 7, changeover_minutes: 5))
      expect([step2.total_minutes, Events::TimeSchedule.format_time(step2.planned_end), step2.remaining_label])
        .to eq [329, "22:29", "29分超過"]
    end

    def summary(plan)
      [plan.key, plan.fits?, plan.delta_label, Events::TimeSchedule.format_time(plan.schedule.planned_end), plan.schedule.remaining_label]
    end

    it "収まる案を先に、変える項目が少ない順に最大3件。各案は既存の計算結果で、個別指定のバンドと開始・終了時刻は変えない" do
      adjustments = described_class.new(event.reload, base)
      expect(adjustments.status).to eq :over
      expect(adjustments.over_minutes).to eq 106
      plans = adjustments.plans
      expect(plans.map { |plan| summary(plan) }).to eq [
        [:keep_operations, true, "116分短縮", "21:50", "余り10分"],
        [:combined, true, "107分短縮", "21:59", "余り1分"],
        [:keep_performance, false, "60分短縮", "22:46", "46分超過"]
      ]
      expect(plans.map { |plan| plan.changes.map(&:description) }).to eq [
        ["共通のバンド枠：1組40分 → 20分（「共通の時間」の4組、計80分短縮）",
         "セッション：1曲8分 → 5分（12曲、計36分短縮）"],
        ["共通のバンド枠：1組40分 → 30分（「共通の時間」の4組、計40分短縮）",
         "セッション：1曲8分 → 7分（12曲、計12分短縮）",
         "転換：1回10分 → 5分（5回、計25分短縮）。当日の機材入れ替えに使えるのは1回5分です",
         "準備：30分 → 15分（15分短縮）",
         "片付け：30分 → 15分（15分短縮）"],
        ["転換：1回10分 → 5分（5回、計25分短縮）。当日の機材入れ替えに使えるのは1回5分です",
         "休憩：1回10分 → 5分（1回、計5分短縮）",
         "準備：30分 → 15分（15分短縮）",
         "片付け：30分 → 15分（15分短縮）"]
      ]

      plans.each do |plan|
        # 見積もりではなく、既存の計算処理に通した結果と一致する。
        # 持ち時間を変えると休憩の位置が動き得るので、終了時刻・余り／超過・「要確認」・休憩を含む全行を比べる。
        recomputed = schedule_for(plan.settings)
        expect([recomputed.total_minutes, recomputed.planned_end, recomputed.remaining_label, recomputed.warning_count])
          .to eq [plan.schedule.total_minutes, plan.schedule.planned_end, plan.schedule.remaining_label, plan.schedule.warning_count]
        expect(recomputed.rows.map(&:to_h)).to eq plan.schedule.rows.map(&:to_h)
        expect(recomputed.warning_count).to be <= adjustments.base_schedule.warning_count
        expect(plan.settings.band_overrides).to eq(solo.id => 30)
        expect([plan.settings.start_time_text, plan.settings.end_time_text, plan.settings.break_count]).to eq ["17:00", "22:00", 1]
        expect(recomputed.rows.find { |row| row.kind == :band && row.title.include?("個別30分バンド") }.minutes).to eq 30
        # 準備・片付け・転換・休憩はゼロにしない。
        expect(%i[prep_minutes cleanup_minutes changeover_minutes break_minutes].map { |key| plan.settings.public_send(key) }).to all(be >= 5)
      end
      expect(plans.last.shortfall).to eq 46
    end

    it "妥当な設定で収まらないときは、一番縮む案と残りの不足分を示す" do
      adjustments = described_class.new(event.reload, base.with(end_time: "20:00"))
      expect(adjustments.over_minutes).to eq 226
      expect(adjustments.plans).not_to be_empty
      expect(adjustments.plans).to all(satisfy { |plan| !plan.fits? })
      best = adjustments.plans.first
      expect(best.key).to eq :combined
      expect(best.shortfall).to eq 226 - (80 + 36 + 25 + 5 + 15 + 15)
    end

    it "余りがあるときは、演奏に配る案・転換と休憩に回す案・予備時間として残す案を出す。どの案も終了時刻を超えない" do
      adjustments = described_class.new(event.reload, base.with(band_minutes: 30, session_song_minutes: 7, end_time: "23:30"))
      expect(adjustments.status).to eq :surplus
      expect(adjustments.base_schedule.remaining_minutes).to eq 36
      plans = adjustments.plans
      expect(plans.map(&:key)).to eq %i[extend_performance relax_operations reserve]
      expect(plans.first.changes.map(&:description)).to eq ["セッション：1曲7分 → 10分（12曲、計36分延長）"]
      expect(plans.map { |plan| plan.schedule.remaining_minutes }).to all(be >= 0)
      expect(plans[1].changes.map(&:field)).to all(satisfy { |field| %i[changeover_minutes break_minutes].include?(field) })
      reserve = plans.last
      expect([reserve.changes, reserve.delta_label, reserve.schedule.remaining_label]).to eq [[], "変更なし", "余り36分"]
      expect(reserve.lead).to eq "設定は変えずに、余り36分を予備時間として残します。"
    end

    it "ぴったりなら案は出さない" do
      adjustments = described_class.new(event.reload, base.with(end_time: "23:46"))
      expect(adjustments.status).to eq :exact
      expect(adjustments.plans).to eq []
    end

    it "ドラマーの連続に関する「要確認」が今より増える案は出さない" do
      allow_any_instance_of(Events::TimeSchedule).to receive(:warning_count).and_wrap_original do |original|
        original.receiver.settings.changeover_minutes < 10 ? 1 : original.call
      end
      plans = described_class.new(event.reload, base).plans
      expect(plans).not_to be_empty
      expect(plans.flat_map { |plan| plan.changes.map(&:field) }).not_to include(:changeover_minutes)
    end
  end

  it "バンド内でドラムが6曲続く「要確認」は、案を適用しても増えない" do
    band("ロングバンド", drum: "ドラムA", songs: (1..6).map { |n| "ロング曲#{n}" })
    3.times { |index| session_song("セッション#{index + 1}", drum: "ドラムB") }
    base = settings(end_time: "18:30")
    adjustments = described_class.new(event.reload, base)
    expect(adjustments.base_schedule.warning_count).to eq 1
    expect(adjustments.plans).not_to be_empty
    expect(adjustments.plans.map { |plan| plan.schedule.warning_count }).to all(eq 1)
  end
end
