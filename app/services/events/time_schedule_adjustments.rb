module Events
  # タイムスケジュールの「時間の調整案」。今の設定から、既存フォームで選べる値だけを変えた候補を作り、
  # 既存の計算(Events::TimeSchedule)に通して比べた上位を最大3件返す。設定の保存はしない。
  #
  # - 変えない: 開始・終了時刻、出演者、曲数・曲順、休憩回数、個別指定したバンドの持ち時間。
  #   共通のバンド枠は「共通の時間」を選んでいる組にだけ効く(係数は TimeSchedule#minute_coefficients)。
  # - 下限: 準備・片付け15分、転換・休憩5分、共通のバンド枠20分、セッション1曲5分(今の値がそれより小さければ今の値)。
  #   ぴったりにするために運営の時間をゼロにはしない。
  # - 曲順・バンドのまとまり・休憩の位置は持ち時間で変わらないので、所要時間は設定値の一次式で見積もって候補を絞り、
  #   上位だけを TimeSchedule で計算し直して確かめる。「要確認」が今より増える案は出さない。
  # - 超過: 時間内に収まる案を優先し、同程度なら変える項目が少ない案。収まらなければ一番縮む案と不足分を示す。
  # - 余り: 演奏に配る案・転換と休憩に回す案・予備時間として残す案。
  class TimeScheduleAdjustments
    FIELDS = {
      band_minutes: { group: :performance, label: "共通のバンド枠", unit: "組", floor: 20, raise: 20, max: 120 },
      session_song_minutes: { group: :performance, label: "セッション", unit: "曲", floor: 5, raise: 4, max: 20 },
      changeover_minutes: { group: :operations, label: "転換", unit: "回", floor: 5, raise: 10, max: 30 },
      break_minutes: { group: :operations, label: "休憩", unit: "回", floor: 5, raise: 10, max: 30 },
      prep_minutes: { group: :operations, label: "準備", floor: 15, step: 5 },
      cleanup_minutes: { group: :operations, label: "片付け", floor: 15, step: 5 }
    }.freeze
    PERFORMANCE_FIELDS = FIELDS.select { |_, spec| spec[:group] == :performance }.keys.freeze
    OPERATION_FIELDS = FIELDS.select { |_, spec| spec[:group] == :operations }.keys.freeze
    MAX_PLANS = 3
    VERIFY_PER_FAMILY = 5
    COMBINED_VALUES_PER_FIELD = 7

    FAMILIES = {
      keep_performance: { title: "演奏時間を保つ案", lead: "バンド・セッションの持ち時間はそのままに、準備・転換・休憩・片付けを詰めます。" },
      keep_operations: { title: "運営時間を保つ案", lead: "準備・転換・休憩・片付けはそのままに、演奏の持ち時間を短くします。" },
      combined: { title: "複数項目を組み合わせる案", lead: "準備・転換・休憩・片付けを詰めたうえで、足りない分だけ演奏の持ち時間を短くします。" },
      extend_performance: { title: "演奏時間を延ばす案", lead: "余りをセッションと「共通の時間」のバンド枠に配ります。" },
      relax_operations: { title: "転換・休憩に余裕を持たせる案", lead: "余りを転換・休憩に回して、当日の遅れに備えます。" },
      reserve: { title: "予備時間として残す案", lead: "設定は変えずに、余りを予備時間として残します。" }
    }.freeze

    Change = Struct.new(:field, :from, :to, :count, keyword_init: true) do
      def minutes
        (to - from) * count
      end

      def description
        spec = FIELDS.fetch(field)
        verb = minutes.negative? ? "短縮" : "延長"
        per = spec[:unit] ? "1#{spec[:unit]}" : ""
        scope = spec[:unit] ? "#{count}#{spec[:unit]}、計#{minutes.abs}分#{verb}" : "#{minutes.abs}分#{verb}"
        scope = "「共通の時間」の#{scope}" if field == :band_minutes
        text = "#{spec[:label]}：#{per}#{from}分 → #{to}分（#{scope}）"
        text += "。当日の機材入れ替えに使えるのは1回#{to}分です" if field == :changeover_minutes
        text
      end
    end

    Plan = Struct.new(:key, :changes, :settings, :schedule, :base_schedule, keyword_init: true) do
      def title
        FAMILIES.fetch(key)[:title]
      end

      def lead
        return "設定は変えずに、余り#{base_schedule.remaining_minutes}分を予備時間として残します。" if reserve?

        FAMILIES.fetch(key)[:lead]
      end

      def reserve?
        key == :reserve
      end

      # 現在からの増減(分)。短縮は負。
      def delta_minutes
        schedule.total_minutes - base_schedule.total_minutes
      end

      def delta_label
        return "変更なし" if delta_minutes.zero?

        "#{delta_minutes.abs}分#{delta_minutes.negative? ? '短縮' : '延長'}"
      end

      def fits?
        schedule.remaining_minutes >= 0
      end

      def shortfall
        [-schedule.remaining_minutes, 0].max
      end
    end

    attr_reader :base_schedule

    def initialize(event, settings, schedule: nil)
      @event = event
      @settings = settings
      @base_schedule = schedule || TimeSchedule.new(event, settings)
      @coefficients = @base_schedule.minute_coefficients
      # 一次式の定数部分(個別指定バンドの持ち時間など、調整案で変えない時間)。
      @fixed_minutes = @base_schedule.total_minutes - FIELDS.keys.sum { |field| @coefficients[field] * current(field) }
    end

    def status
      remaining = @base_schedule.remaining_minutes
      if remaining.negative? then :over
      elsif remaining.positive? then :surplus
      else :exact
      end
    end

    def over_minutes
      [-@base_schedule.remaining_minutes, 0].max
    end

    def plans
      @plans ||= case status
                 when :over then over_plans
                 when :surplus then surplus_plans
                 else []
                 end
    end

    def plan(key)
      plans.find { |candidate| candidate.key.to_s == key.to_s }
    end

    private

    def over_plans
      found = [
        best_plan(:keep_operations, PERFORMANCE_FIELDS, :down),
        best_plan(:keep_performance, OPERATION_FIELDS, :down),
        best_plan(:combined, FIELDS.keys, :down)
      ].compact
      # 収まる案 → 不足が少ない案 → 変える項目が少ない案 → 余りが少ない(削りすぎない)案。
      unique(found.sort_by { |plan| [plan.fits? ? 0 : 1, plan.shortfall, plan.changes.size, plan.schedule.remaining_minutes] })
    end

    def surplus_plans
      found = [
        best_plan(:extend_performance, PERFORMANCE_FIELDS, :up),
        best_plan(:relax_operations, %i[changeover_minutes break_minutes], :up)
      ].compact.sort_by { |plan| [plan.schedule.remaining_minutes, plan.changes.size] }
      reserve = Plan.new(key: :reserve, changes: [], settings: @settings, schedule: @base_schedule, base_schedule: @base_schedule)
      unique(found).first(MAX_PLANS - 1) + [reserve]
    end

    def unique(found)
      found.uniq { |plan| plan.settings.fingerprint }.first(MAX_PLANS)
    end

    # 候補を一次式で見積もって並べ、上位を実際に計算して確かめた中で一番良い案。
    def best_plan(key, fields, direction)
      fields = fields.select { |field| @coefficients[field].positive? }
      return nil if fields.empty?

      lists = fields.map { |field| candidate_values(field, direction) }
      lists = lists.map { |values| sample(values, COMBINED_VALUES_PER_FIELD) } if key == :combined
      shortlisted = lists.first.product(*lists.drop(1)).filter_map do |values|
        changes = fields.zip(values).to_h.reject { |field, value| value == current(field) }
        next if changes.empty?
        next if key == :combined && !(changes.keys.intersect?(PERFORMANCE_FIELDS) && changes.keys.intersect?(OPERATION_FIELDS))

        remaining = @settings.available_minutes - estimated_total(changes)
        rank = rank_for(key, direction, changes, remaining)
        [rank, changes] if rank
      end.min_by(VERIFY_PER_FAMILY, &:first)

      shortlisted.filter_map { |_, changes| build_plan(key, direction, changes) }
                 .min_by { |plan| rank_for(key, direction, plan.changes.to_h { |c| [c.field, c.to] }, plan.schedule.remaining_minutes) }
    end

    def build_plan(key, direction, changes)
      settings = @settings.with(changes)
      return nil unless settings.valid?

      schedule = TimeSchedule.new(@event, settings)
      return nil if schedule.warning_count > @base_schedule.warning_count
      return nil if rank_for(key, direction, changes, schedule.remaining_minutes).nil?

      change_list = changes.map { |field, value| Change.new(field: field, from: current(field), to: value, count: @coefficients[field]) }
      Plan.new(key: key, changes: change_list, settings: settings, schedule: schedule, base_schedule: @base_schedule)
    end

    # 小さいほど良い。nil は案にしない(縮まない・余りを超える など)。
    def rank_for(key, direction, changes, remaining)
      if direction == :up
        return nil if remaining.negative? || remaining >= @base_schedule.remaining_minutes

        return [remaining, changes.size, magnitude(changes)]
      end
      return nil if remaining <= @base_schedule.remaining_minutes

      fits = remaining >= 0 ? 0 : 1
      shortfall = [-remaining, 0].max
      if key == :combined
        # 組み合わせは、運営の時間を詰めたうえで演奏の短縮(分)が最も少ない案を優先する(他の2案との違い)。
        [fits, shortfall, performance_cut(changes), changes.size, remaining]
      else
        [fits, shortfall, changes.size, remaining, magnitude(changes)]
      end
    end

    def estimated_total(changes)
      @fixed_minutes + FIELDS.keys.sum { |field| @coefficients[field] * changes.fetch(field, current(field)) }
    end

    def magnitude(changes)
      changes.sum { |field, value| ratio(field, value) }
    end

    def performance_cut(changes)
      changes.slice(*PERFORMANCE_FIELDS).sum { |field, value| (current(field) - value) * @coefficients[field] }
    end

    def ratio(field, value)
      base = current(field)
      base.zero? ? 1.0 : (value - base).abs.fdiv(base)
    end

    def current(field)
      @settings.public_send(field)
    end

    # フォームで選べる値のうち、下限(上限)から今の値までの候補。
    def candidate_values(field, direction)
      spec = FIELDS.fetch(field)
      value = current(field)
      low, high =
        if direction == :down
          [[spec[:floor], value].min, value]
        else
          [value, [[value + spec[:raise].to_i, spec[:max] || TimeScheduleSettings::MAX_MINUTES].min, value].max]
        end
      values =
        if field == :band_minutes
          TimeScheduleSettings::BAND_MINUTE_OPTIONS.select { |option| option.between?(low, high) }
        elsif field == :session_song_minutes
          TimeScheduleSettings::SESSION_SONG_MINUTE_OPTIONS.select { |option| option.between?(low, high) }
        else
          step = spec[:step] || 1
          (low..high).select { |option| (option % step).zero? }
        end
      (values | [low, value].select { |option| field_option?(field, option) }).sort
    end

    def field_option?(field, value)
      case field
      when :band_minutes then TimeScheduleSettings::BAND_MINUTE_OPTIONS.include?(value) || value == current(field)
      when :session_song_minutes then TimeScheduleSettings::SESSION_SONG_MINUTE_OPTIONS.include?(value) || value == current(field)
      else true
      end
    end

    # 両端を含めて間引く(組み合わせ案の候補数を抑える)。
    def sample(values, count)
      return values if values.size <= count

      (0...count).map { |index| values[(index * (values.size - 1)).fdiv(count - 1).round] }.uniq
    end
  end
end
