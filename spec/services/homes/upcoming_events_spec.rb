require "rails_helper"

RSpec.describe Homes::UpcomingEvents do
  let(:now) { Time.zone.parse("2026-12-07 12:00:00") }

  def event_at(start_time, end_time: start_time + 2.hours, name: nil)
    attrs = { event_start_time: start_time, event_end_time: end_time, event_entry_deadline: start_time - 1.hour }
    attrs[:event_name] = name if name
    create(:event, :event_with_songs, **attrs)
  end

  it "開催中・開催予定だけを、開始が近い順に出す(一覧の「開催予定」と同じ判定)" do
    ended = event_at(now - 3.hours, end_time: now - 1.hour)
    just_ended = event_at(now - 3.hours, end_time: now)
    later = event_at(now + 3.days)
    ongoing = event_at(now - 1.hour, end_time: now + 1.hour)
    sooner = event_at(now + 1.day)

    result = described_class.call(now: now)

    expect(result).to eq [ongoing, sooner, later]
    expect(result).not_to include(ended, just_ended)
  end

  it "同じ開始時刻は id 順で、何度取得しても並びが変わらない" do
    start = now + 2.days
    events = Array.new(3) { event_at(start) }

    expect(described_class.call(now: now)).to eq events.sort_by(&:id)
    expect(described_class.call(now: now)).to eq described_class.call(now: now)
  end

  it "最大5件まで、近いものから出す" do
    events = Array.new(6) { |i| event_at(now + (i + 1).days) }

    expect(described_class.call(now: now)).to eq events.first(5)
  end

  it "対象が無ければ空を返す" do
    event_at(now - 1.day, end_time: now - 1.day + 1.hour)

    expect(described_class.call(now: now)).to eq []
  end
end
