module Events
  # タイムスケジュール作成の「演奏メンバーを調整」。同じ曲・同じパートに有効なエントリーが2人以上ある
  # セッション曲について、主催者が選んだ採用結果(TimeScheduleSettings#members)を、進行表(TimeSchedule)の
  # 演奏回(Performance)にする。エントリー(JoinPartCustomer)は書き換えず、採用結果も保存しない。
  #
  # - 候補: 曲のパート名を PartNameNormalizer で揃えたパートごとの、退会していない担当者(エントリー順)。
  #   正規化できないパート名は表記そのままで1パートとして扱う。バンド曲は対象外(固定メンバーのまま)。
  # - 調整できるのは候補が2人以上のパート。Vo・Gt で同じパートの募集枠が候補の人数以上ある曲(例: Gt を2枠募集して
  #   1人ずつ)は、未編集なら従来どおり全員が同じ回に出演する。変えたときだけ選択を反映する。それ以外は選ぶまで未確定(要調整)。
  # - 採用方法: together(同じ回に出演。候補から1人〜全員をチェックで選ぶ。2人以上を選べるのは Vo・Gt だけ) /
  #   single(1人に絞る・1回演奏。Vo・Gt 以外) / double(交代・2回演奏。1回目・2回目に1人ずつ)。Vo・Gt 以外は各回1人まで。
  #   #297 の twin(2人) / all(全員) / Vo・Gt の single は、読み込み時に together に置き換える(古いURLもそのまま使える)。
  # - 演奏回数は曲ごと。「出演順・メンバー」の「交代で2回演奏」(_rounds = 1 / 2)で決める。_rounds が無い指定(古いURL)は、
  #   どこかのパートが double なら2回演奏(パートが増えても2回まで)。同じ回に出演するパート・調整の要らないパートは
  #   両方の回を担当する。同時に出演する人数が増えても演奏は1枠のまま。
  # - 2回演奏の曲では、回ごとに担当を選べる(Vo・Gt は picks / picks2 に何人でも、それ以外は first / second に1人ずつ)。
  #   両方の回で同じ人を選んだパートは「同じ回に出演」(Vo・Gt)・「1人に絞る」(それ以外)として扱う(同じ人が両方の回を担当)。
  #   1回演奏に戻した曲の double は、1回目の担当だけを使う。
  # - 選び直しが要る指定(別の曲・パートの候補、同じ人の二重指定、編集中に取り消されたエントリー、
  #   Vo・Gt 以外の同時複数採用)は、その曲・パートを未確定にして problems に理由を載せる。未確定の担当者は
  #   採用済みとして出さない(進行表・Excel では「要調整（候補：…）」)。
  class TimeScheduleMembers
    MODES = %w[together single double].freeze
    # 受け付けるが together に置き換える #297 の指定。
    LEGACY_MODES = %w[twin all].freeze
    TWIN_PARTS = %w[Vocal Guitar].freeze
    PART_ORDER = %w[Vocal Guitar Bass Drums Keyboard Other].freeze
    PART_LABELS = { "Vocal" => "Vo", "Guitar" => "Gt", "Bass" => "Ba", "Drums" => "Dr", "Keyboard" => "Key", "Other" => "Other" }.freeze
    NONE = "—".freeze
    RECRUITING = "募集中".freeze
    PENDING = "要調整".freeze
    # 曲ごとの演奏回数の指定(schedule[members][<曲ID>][_rounds])。パート名と重ならない名前にしている。
    ROUNDS_KEY = "_rounds".freeze

    # 曲の1パート。candidates は退会していない担当者(エントリー順)、slot_count は同じパートの募集枠の数。
    # choice は主催者が送った採用結果(未編集なら nil)。初期値と同じ内容が送られた場合も未編集として扱う。
    # song_rounds は曲の演奏回数の指定(1 / 2。指定が無ければ nil)。
    Group = Struct.new(:song, :key, :candidates, :slot_count, :choice, :problems, :song_rounds, keyword_init: true) do
      def label
        PART_LABELS.fetch(key, key)
      end

      def adjust?
        candidates.size >= 2
      end

      def twin_allowed?
        TWIN_PARTS.include?(key)
      end

      # Vo・Gt で募集枠が候補の人数以上ある(例: Gt 2枠に1人ずつ)。曲がはじめから複数人で演奏する形なので、
      # 未編集なら従来どおり全員が同じ回に出演する。主催者が変えた場合だけ選択を反映する。
      def keeps_all_by_default?
        adjust? && twin_allowed? && candidates.size <= slot_count
      end

      # 未編集のときの採用結果。nil は選ぶまで未確定。
      def default_choice
        { "mode" => "together", "picks" => candidate_ids } if keeps_all_by_default?
      end

      def customized?
        !choice.nil? && signature(normalized_choice) != signature(default_choice)
      end

      def effective_choice
        customized? ? normalized_choice : default_choice
      end

      # 送られた指定を together / single / double にそろえる(#297 の twin・all、Vo・Gt の single、回ごとの選択)。
      def normalized_choice
        return nil if choice.nil?

        case choice["mode"]
        when "twin" then { "mode" => "together", "picks" => [choice["first"], choice["second"]].compact }
        when "all" then { "mode" => "together", "picks" => candidate_ids }
        when "single" then twin_allowed? ? { "mode" => "together", "picks" => [choice["first"]].compact } : choice
        when "together" then { "mode" => "together", "picks" => Array(choice["picks"]) }
        when "double" then normalized_double
        else choice
        end
      end

      # 回ごとの選択。1回演奏に戻した曲は1回目だけ、両方の回で同じ人なら「両方の回を担当」にする。
      def normalized_double
        if twin_allowed?
          first = Array(choice["picks"]).presence || [choice["first"]].compact
          second = Array(choice["picks2"]).presence || [choice["second"]].compact
          return { "mode" => "together", "picks" => first } if song_rounds == 1
          return { "mode" => "together", "picks" => first } if first.any? && first.sort == second.sort

          { "mode" => "double", "picks" => first, "picks2" => second }
        else
          return { "mode" => "single", "first" => choice["first"] }.compact if song_rounds == 1
          return { "mode" => "single", "first" => choice["first"] } if choice["first"] && choice["first"] == choice["second"]

          { "mode" => "double", "first" => choice["first"], "second" => choice["second"] }.compact
        end
      end

      def mode
        effective_choice && effective_choice["mode"]
      end

      def candidate_ids
        candidates.map(&:id)
      end

      def candidate_names
        candidates.map(&:name).join("・")
      end

      # together で選んだ人(エントリー順)。
      def picks
        ids = Array(effective_choice && effective_choice["picks"])
        candidates.select { |customer| ids.include?(customer.id) }
      end

      # 回ごとの採用者(会員の配列)。nil は未確定。
      def assigned(round)
        return candidates unless adjust?
        return nil if problems.any? || mode.nil?

        case mode
        when "together" then picks.presence
        when "single" then chosen[0] && [chosen[0]]
        when "double" then twin_allowed? ? round_picks(round).presence : chosen[round - 1] && [chosen[round - 1]]
        end
      end

      # 2回演奏で回ごとに選んだ Vo・Gt の人(エントリー順)。
      def round_picks(round)
        ids = Array(effective_choice[round == 1 ? "picks" : "picks2"])
        candidates.select { |customer| ids.include?(customer.id) }
      end

      # 「出演順・メンバー」でその回にチェックを付けておく人の ID(候補だけ。選び直しが要る指定は付けない)。
      def selected_ids(round)
        return [] if problems.any? || mode.nil?

        Array(assigned(round)).map(&:id)
      end

      def chosen
        by_id = candidates.index_by(&:id)
        [effective_choice["first"], effective_choice["second"]].map { |id| by_id[id] }
      end

      # 回ごとの担当の状態。:assigned(採用済み) / :pending(候補が残っていて未確定) / :recruiting(エントリーなし)。
      # 進行表の担当欄・「担当：」の行・曲別一覧はどれもこれを使う(表示が食い違わないように)。
      def state(round)
        return :recruiting if candidates.empty?

        assigned(round).nil? ? :pending : :assigned
      end

      # 回ごとの担当の表示。採用済みは名前(separator でつなぐ)、未確定は「要調整（候補：…）」、エントリーなしは「募集中」。
      # 未確定の候補は採用済みとしては出さない。
      def names_text(round, separator: "・")
        case state(round)
        when :recruiting then RECRUITING
        when :pending then "#{PENDING}（候補：#{candidate_names}）"
        else assigned(round).map(&:name).join(separator)
        end
      end

      # 調整が要るのに、まだどの回も確定していない部分がある。
      def pending?
        adjust? && (problems.any? || mode.nil? || rounds.times.any? { |index| assigned(index + 1).nil? })
      end

      def rounds
        mode == "double" ? 2 : 1
      end

      private

      def signature(value)
        return nil if value.nil?

        case value["mode"]
        when "together" then ["together", Array(value["picks"]).sort]
        when "double" then ["double", value["first"], value["second"], Array(value["picks"]).sort, Array(value["picks2"]).sort]
        else [value["mode"], value["first"]]
        end
      end
    end

    # 進行表の1演奏(セッション曲の1回分)。PerformanceOrderSuggester には曲の代わりにこれを渡し、
    # 実際に採用したドラム・ベースで曲順を決める(part_customer_ids)。
    Performance = Struct.new(:song, :round, :rounds, :groups, keyword_init: true) do
      def id
        token
      end

      def token
        rounds == 1 ? "s#{song.id}" : "s#{song.id}-#{round}"
      end

      def band_performance?
        false
      end

      def event_band_id
        nil
      end

      def event_band
        nil
      end

      def title_suffix
        rounds == 1 ? "" : "（#{round}回目）"
      end

      def adjusted?
        groups.any?(&:adjust?)
      end

      def pending_groups
        groups.select { |group| group.adjust? && (group.problems.any? || group.assigned(round).nil?) }
      end

      # PerformanceOrderSuggester と同じ形。nil: 不明(未確定・退会済みだけ) / []: パートなし / 会員ID
      def part_customer_ids(part)
        group = groups.find { |candidate| candidate.key == part }
        return [] if group.nil?

        people = group.assigned(round)
        people&.map(&:id)&.sort.presence
      end

      # 進行表の担当欄(ドラム・ベース)と、担当の行に出す名前。
      def part_label(part)
        group = groups.find { |candidate| candidate.key == part }
        return NONE if group.nil?

        group.names_text(round)
      end

      # 「担当：Vo A・B（ツイン）／Dr C」(調整した曲だけ。進行表の内容欄の2行目)。
      def member_line
        parts = groups.map do |group|
          text = "#{group.label} #{part_label(group.key)}"
          people = group.adjust? && group.assigned(round)
          if people
            text += "（ツイン）" if people.size == 2
            text += "（#{people.size}人）" if people.size >= 3
            text += "（両方の回を担当）" if rounds == 2 && group.mode != "double" && people.size == 1
          end
          text
        end
        "担当：#{parts.join('／')}"
      end

      def pending_note
        pending = pending_groups
        return nil if pending.empty?

        verb = pending.any? { |group| group.problems.any? } ? "選び直して" : "選んで"
        "#{PENDING}：#{pending.map(&:label).join('・')}の担当者を「出演順・メンバー」で#{verb}ください。"
      end
    end

    # session_songs はイベントの全セッション曲(未成立を含む。人別のエントリー数に使う)。
    attr_reader :groups_by_song, :session_songs, :songs_by_id

    # songs は進行表に載る曲(TimeSchedule と同じ)。all_songs はイベントの全曲(別の曲の候補かを見分けるため)。
    # choices は TimeScheduleSettings#members。
    def initialize(songs, choices, all_songs: songs)
      @choices = choices || {}
      @songs_by_id = songs.reject(&:band_performance?).index_by(&:id)
      @session_songs = all_songs.reject(&:band_performance?)
      @groups_by_song = @songs_by_id.transform_values { |song| build_groups(song) }
      @entries_by_customer = index_entries(all_songs)
      @groups_by_song.each_value { |groups| groups.each { |group| validate(group) } }
    end

    # 曲の演奏回(1回か2回)。
    def performances_for(song)
      groups = @groups_by_song.fetch(song.id)
      rounds = rounds_for(song.id)
      (1..rounds).map { |round| Performance.new(song: song, round: round, rounds: rounds, groups: groups) }
    end

    # 曲の演奏回数。_rounds の指定(調整できる曲だけ)、無ければ double のパートがあるかで決める。
    def rounds_for(song_id)
      groups = @groups_by_song.fetch(song_id, [])
      return 1 if groups.none?(&:adjust?)

      requested = @choices.dig(song_id, ROUNDS_KEY)
      return requested if [1, 2].include?(requested)

      groups.any? { |group| group.adjust? && group.mode == "double" } ? 2 : 1
    end

    # 調整が要る曲(画面の「演奏メンバーを調整」に出す曲)。
    def adjustable_songs
      @groups_by_song.select { |_, groups| groups.any?(&:adjust?) }.keys
    end

    def adjust_groups(song_id)
      @groups_by_song.fetch(song_id, []).select(&:adjust?)
    end

    def groups(song_id)
      @groups_by_song.fetch(song_id, [])
    end

    def any?
      adjustable_songs.any?
    end

    def pending_count
      @groups_by_song.values.flatten.count(&:pending?)
    end

    def self.part_key(join_part)
      PerformanceHistory::PartNameNormalizer.normalize(join_part.join_part_name) || join_part.join_part_name.to_s.strip
    end

    private

    def build_groups(song)
      by_key = song.join_parts.group_by { |join_part| self.class.part_key(join_part) }
      choices = @choices.fetch(song.id, {})
      rounds = choices[ROUNDS_KEY]
      by_key.sort_by { |key, _| [PART_ORDER.index(key) || PART_ORDER.size, key] }.map do |key, join_parts|
        # エントリー順(JoinPartCustomer の作成順)。同じ人が同じパートの別枠にいても1人として数える。
        candidates = join_parts.flat_map(&:join_part_customers).sort_by(&:id).map(&:customer)
                               .compact.reject(&:is_deleted).uniq(&:id)
        Group.new(song: song, key: key, candidates: candidates, slot_count: join_parts.size, choice: choices[key],
                  problems: [], song_rounds: rounds)
      end
    end

    # 会員ID => [[曲, パート], ...](今のエントリー)。
    def index_entries(all_songs)
      all_songs.reject(&:band_performance?).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |song, index|
        song.join_parts.each do |join_part|
          join_part.join_part_customers.each do |record|
            next if record.customer.nil? || record.customer.is_deleted

            index[record.customer_id] << [song, self.class.part_key(join_part)]
          end
        end
      end
    end

    def validate(group)
      return unless group.adjust? && group.customized?

      choice = group.normalized_choice
      # 同じ回の中で選んだ人(2回演奏の Vo・Gt は回ごと)。同じ人が両方の回を担当するのは構わない。
      rounds =
        case choice["mode"]
        when "together" then [choice["picks"]]
        when "double" then group.twin_allowed? ? [choice["picks"], choice["picks2"]] : [[choice["first"], choice["second"]].compact]
        else [[choice["first"]].compact]
        end
      rounds = rounds.map { |ids| Array(ids) }
      picked = rounds.flatten
      if choice["mode"] == "together" && !group.twin_allowed? && picked.size > 1
        group.problems << "#{group.label}は同じ回に複数人を採用できません（#{group.label}は各回1人まで。同じ回に複数人を採用できるのはVo・Gtだけです）。"
      end
      if rounds.any? { |ids| ids.size != ids.uniq.size }
        group.problems << "#{group.label}に同じ人を2回指定しています。別の人を選んでください。"
      end
      picked.uniq.each do |id|
        next if group.candidate_ids.include?(id)

        group.problems << not_candidate_message(group, id)
      end
    end

    def not_candidate_message(group, customer_id)
      others = @entries_by_customer[customer_id].reject { |song, key| song.id == group.song.id && key == group.key }
      if others.any?
        song, key = others.first
        where = song.id == group.song.id ? "この曲の#{PART_LABELS.fetch(key, key)}" : "「#{song.song_name}」の#{PART_LABELS.fetch(key, key)}"
        "選んだ人は#{group.label}の候補ではありません（#{where}の候補です）。#{group.label}の候補から選び直してください。"
      else
        "選んだ人は今#{group.label}にエントリーしていません（編集中に取り消された可能性があります）。候補から選び直してください。"
      end
    end
  end
end
