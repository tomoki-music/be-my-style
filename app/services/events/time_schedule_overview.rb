module Events
  # 「演奏メンバーを調整」の横に出す一覧。採用結果(TimeScheduleMembers)から、
  # - 曲別の演奏メンバー: 進行表に載るセッション曲すべての演奏回ごとのパート別担当(未確定は「要調整」)
  # - 人別の出演状況: エントリー曲数・出演曲数・出演回数(と内訳)
  # を作る。画面での選択の途中経過は time_schedule_members.js が同じ規則で数え直す(to_json_data を渡す)。
  #
  # 数え方:
  # - エントリー曲数: このイベントのセッション曲(未成立の曲も含む)のうち、有効なエントリーがある曲の数。
  #   同じ曲の複数パートに応募しても1曲。未成立の曲は内訳で「未成立」と分かるようにする。
  # - 出演曲数: 今の選択で採用が確定した回が1回でもあるセッション曲の数。同じ曲の2回演奏・複数パートでも1曲。
  #   曲は Song のレコードで区別する(別々に登録された同名曲は別の曲)。
  # - 出演回数: 今の進行表に載るセッション曲の演奏回のうち、どれかのパートに採用された回の数。
  #   同じ回に複数パートで載っても1回、同じ曲の1回目・2回目の両方なら2回。未確定(要調整)の回は数えない。
  # - バンド出演: バンドの固定メンバー(会員)として載るバンドの数。セッションとは分けて数える。
  #   会員ではない表示名だけの出演者は、同じ名前の会員がいても同じ人として扱わない(人別には載せない)。
  class TimeScheduleOverview
    Part = Struct.new(:label, :names, :state, keyword_init: true) # state: assigned / pending / recruiting
    SongRow = Struct.new(:song, :round, :rounds, :parts, keyword_init: true) do
      def title
        [song.song_name + (rounds == 1 ? "" : "（#{round}回目）"), song.artist_name.presence].compact.join(" / ")
      end

      def pending?
        parts.any? { |part| part.state == :pending }
      end
    end
    Entry = Struct.new(:song, :part_labels, :established, :appearances, :pending, keyword_init: true)
    Person = Struct.new(:id, :name, :entries, :bands, keyword_init: true) do
      def entry_count
        entries.size
      end

      def appearance_count
        entries.sum { |entry| entry.appearances.size }
      end

      def performing_song_count
        entries.count { |entry| entry.appearances.any? }
      end

      def band_count
        bands.size
      end
    end

    SCOPE_NOTE = "エントリー＝このイベントのセッション曲（未成立の曲を含む）のうち、有効なエントリーがある曲の数。" \
                 "出演＝今の選択で採用が確定した曲の数（同じ曲の2回演奏や複数パートは1曲）。" \
                 "かっこ内は、今の進行表に載るセッション曲の演奏回のうち採用された回の数（未確定・要調整の回は数えません）。" \
                 "バンド出演は別に数えます（名前だけの出演者は含みません）。".freeze

    def initialize(members, bands: [])
      @members = members
      @bands = bands
    end

    def song_rows
      @song_rows ||= @members.groups_by_song.flat_map do |song_id, groups|
        song = groups.first&.song || @members.songs_by_id[song_id]
        @members.performances_for(song).map do |performance|
          SongRow.new(song: song, round: performance.round, rounds: performance.rounds,
                      parts: groups.map { |group| part_for(group, performance.round) })
        end
      end
    end

    def people
      @people ||= begin
        people = {}
        @members.session_songs.each do |song|
          entries_by_customer(song).each do |customer, labels|
            person = people[customer.id] ||= Person.new(id: customer.id, name: customer.name, entries: [], bands: [])
            person.entries << entry_for(song, customer, labels)
          end
        end
        @bands.each do |band|
          band.members.select(&:customer_member?).group_by(&:customer).each do |customer, records|
            person = people[customer.id] ||= Person.new(id: customer.id, name: customer.name, entries: [], bands: [])
            person.bands << [band.name, records.map { |record| part_label(record.part_name) }.compact.uniq]
          end
        end
        people.values.sort_by { |person| [person.name.to_s, person.id] }
      end
    end

    def person(customer_id)
      @people_by_id ||= people.index_by(&:id)
      @people_by_id[customer_id]
    end

    def self.counts_label(person)
      text = "エントリー#{person.entry_count}曲 → 出演#{person.performing_song_count}曲"
      text += "（#{person.appearance_count}回）" if person.appearance_count.positive?
      text += "・バンド#{person.band_count}" if person.band_count.positive?
      text
    end

    # 候補のプルダウンの選択肢。
    def self.option_label(name, person)
      "#{name}：#{counts_label(person)}"
    end

    def self.entry_text(entry)
      "#{entry.song.song_name}［#{entry.part_labels.join('・')}］：#{appearance_text(entry)}"
    end

    def self.band_text(name, parts)
      "🎸 #{name}#{parts.any? ? "［#{parts.join('・')}］" : ''}：バンド出演"
    end

    def self.appearance_text(entry)
      return "未成立（進行表に載りません）" unless entry.established

      adopted = entry.appearances.map do |round, rounds, labels|
        [rounds == 2 ? "#{round}回目" : nil, labels.join("・")].compact.join(" ")
      end
      text = adopted.any? ? "採用：#{adopted.join('／')}" : "採用なし"
      text += "（#{TimeScheduleMembers::PENDING}あり）" if entry.pending
      text
    end

    # JS が編集中の選択から数え直すためのデータ。
    def to_json_data
      {
        songs: @members.groups_by_song.map do |song_id, groups|
          song = groups.first&.song || @members.songs_by_id[song_id]
          { id: song.id, title: song.song_name, artist: song.artist_name.to_s,
            parts: groups.map do |group|
              { key: group.key, label: group.label, adjust: group.adjust?, candidates: group.candidate_ids }
            end }
        end,
        people: people.map do |person|
          { id: person.id, name: person.name,
            entries: person.entries.map do |entry|
              { songId: entry.song.id, title: entry.song.song_name, parts: entry.part_labels, established: entry.established }
            end,
            bands: person.bands.map { |name, parts| { name: name, parts: parts } } }
        end,
        labels: { pending: TimeScheduleMembers::PENDING, recruiting: TimeScheduleMembers::RECRUITING, none: TimeScheduleMembers::NONE }
      }
    end

    private

    def part_label(name)
      return nil if name.blank?

      key = PerformanceHistory::PartNameNormalizer.normalize(name) || name.to_s.strip
      TimeScheduleMembers::PART_LABELS.fetch(key, key)
    end

    def part_for(group, round)
      people = group.assigned(round)
      if group.candidates.empty?
        Part.new(label: group.label, names: TimeScheduleMembers::RECRUITING, state: :recruiting)
      elsif people.nil?
        Part.new(label: group.label, names: "#{TimeScheduleMembers::PENDING}（候補：#{group.candidate_names}）", state: :pending)
      else
        Part.new(label: group.label, names: people.map(&:name).join("・"), state: :assigned)
      end
    end

    # 会員 => [パートの表示名...](エントリー順)。退会者は除く。
    def entries_by_customer(song)
      result = {}
      song.join_parts.sort_by(&:id).each do |join_part|
        key = TimeScheduleMembers.part_key(join_part)
        label = TimeScheduleMembers::PART_LABELS.fetch(key, key)
        join_part.join_part_customers.sort_by(&:id).each do |record|
          customer = record.customer
          next if customer.nil? || customer.is_deleted

          (result[customer] ||= []) << label
        end
      end
      result.transform_values(&:uniq)
    end

    def entry_for(song, customer, labels)
      groups = @members.groups_by_song[song.id]
      return Entry.new(song: song, part_labels: labels, established: false, appearances: [], pending: false) if groups.nil?

      appearances = []
      pending = false
      @members.performances_for(song).each do |performance|
        candidate_groups = groups.select { |group| group.candidate_ids.include?(customer.id) }
        adopted = candidate_groups.select { |group| group.assigned(performance.round)&.any? { |person| person.id == customer.id } }
        pending ||= candidate_groups.any? { |group| group.assigned(performance.round).nil? }
        appearances << [performance.round, performance.rounds, adopted.map(&:label)] if adopted.any?
      end
      Entry.new(song: song, part_labels: labels, established: true, appearances: appearances, pending: pending)
    end
  end
end
