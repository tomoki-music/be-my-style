require "rails_helper"

module PerformanceOrderSuggesterSpec
  FakeCustomer = Struct.new(:id, :is_deleted, keyword_init: true)
  FakeJoinPart = Struct.new(:join_part_name, :customers, keyword_init: true)
  FakeMember = Struct.new(:part_name, :customer_id, :customer_member, keyword_init: true) do
    def customer_member?
      customer_member
    end
  end
  FakeBand = Struct.new(:id, :members, keyword_init: true) do
    def member_for(part_name)
      members.detect { |member| member.part_name == part_name }
    end
  end
  FakeSong = Struct.new(:id, :song_name, :join_parts, :event_band, keyword_init: true) do
    def band_performance?
      event_band.present?
    end

    def event_band_id
      event_band&.id
    end
  end
end

RSpec.describe Events::PerformanceOrderSuggester do
  let(:next_id) { [0] }

  def session_song(name, drummers: [], drum_part: true, others: {})
    parts = others.map { |part, ids| PerformanceOrderSuggesterSpec::FakeJoinPart.new(join_part_name: part, customers: ids.map { |id| PerformanceOrderSuggesterSpec::FakeCustomer.new(id: id, is_deleted: false) }) }
    if drum_part
      parts << PerformanceOrderSuggesterSpec::FakeJoinPart.new(join_part_name: "Dr", customers: drummers.map { |id| PerformanceOrderSuggesterSpec::FakeCustomer.new(id: id, is_deleted: false) })
    end
    PerformanceOrderSuggesterSpec::FakeSong.new(id: next_id[0] += 1, song_name: name, join_parts: parts)
  end

  def band(id, drummer:)
    members = drummer ? [PerformanceOrderSuggesterSpec::FakeMember.new(part_name: "Drums", customer_id: drummer, customer_member: true)] : []
    PerformanceOrderSuggesterSpec::FakeBand.new(id: id, members: members)
  end

  def band_song(name, band)
    PerformanceOrderSuggesterSpec::FakeSong.new(id: next_id[0] += 1, song_name: name, join_parts: [], event_band: band)
  end

  def layout(songs)
    described_class.call(songs).map { |entry| entry.kind == :break ? "休憩" : entry.song.song_name }
  end

  it "同じドラマーの曲を続け、6曲目の前に別ドラマーの曲を挟む" do
    songs = [session_song("B1", drummers: [2])] + (1..6).map { |n| session_song("A#{n}", drummers: [1]) }

    expect(layout(songs)).to eq %w[A1 A2 A3 A4 A5 B1 A6]
  end

  it "交代できる曲が無ければ6曲目の前に休憩目安を入れ、休憩には5曲続いた人を記録する" do
    songs = (1..7).map { |n| session_song("A#{n}", drummers: [1]) }

    entries = described_class.call(songs)
    expect(layout(songs)).to eq %w[A1 A2 A3 A4 A5 休憩 A6 A7]
    expect(entries[5].drummer_ids).to eq [1]
  end

  it "バンドの固定ドラマーは同じ会員IDで数え、セッションからバンドへの連続数を引き継いでバンド内に休憩を入れる" do
    fixed = band(10, drummer: 1)
    songs = (1..4).map { |n| session_song("S#{n}", drummers: [1]) } +
            [band_song("バンド1", fixed), band_song("バンド2", fixed), band_song("バンド3", fixed)]

    expect(layout(songs)).to eq %w[S1 S2 S3 S4 バンド1 休憩 バンド2 バンド3]
  end

  it "バンド内の曲順は変えず、交代曲があればバンドの前に挟んで休憩を避ける" do
    fixed = band(10, drummer: 1)
    songs = (1..4).map { |n| session_song("S#{n}", drummers: [1]) } +
            [session_song("B1", drummers: [2]), band_song("バンド1", fixed), band_song("バンド2", fixed)]

    result = layout(songs)
    expect(result).not_to include("休憩")
    expect(result.index("バンド1") + 1).to eq result.index("バンド2")
  end

  it "Drに複数人いる曲は各人の1曲として数える" do
    songs = (1..5).map { |n| session_song("A#{n}", drummers: [1]) } + [session_song("AB", drummers: [1, 2])]

    expect(layout(songs)).to eq %w[A1 A2 A3 A4 A5 休憩 AB]
  end

  it "ドラマー不明の曲は休憩の根拠にしない(連続数をリセットしない)" do
    unknown_band = band(20, drummer: nil)
    songs = (1..6).map { |n| session_song("A#{n}", drummers: [1]) } + [band_song("不明", unknown_band)]

    expect(layout(songs)).to eq %w[A1 A2 A3 A4 A5 不明 休憩 A6]
  end

  it "Drパートの無い曲は誰も叩かない曲として交代に使える" do
    songs = (1..6).map { |n| session_song("A#{n}", drummers: [1]) } + [session_song("アコースティック", drum_part: false)]

    expect(layout(songs)).to eq %w[A1 A2 A3 A4 A5 アコースティック A6]
  end

  it "同じデータなら毎回同じ結果で、同条件は元の曲順を優先する" do
    songs = [session_song("A1", drummers: [1]), session_song("B1", drummers: [2]), session_song("A2", drummers: [1]),
             session_song("B2", drummers: [2])]

    expect(layout(songs)).to eq %w[A1 A2 B1 B2]
    expect(layout(songs)).to eq layout(songs)
  end
end
