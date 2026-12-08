module Events
  # タイムスケジュール作成の設定値。画面のフォーム(schedule[...])から作り、プレビューとExcelの両方に同じ値を渡す。
  # 保存はしない(イベント本体の時刻や登録済みの曲順は書き換えない)。時刻はその日の0時からの分で持つ。
  class TimeScheduleSettings
    BAND_MINUTE_OPTIONS = (10..120).step(5).to_a.freeze
    SESSION_SONG_MINUTE_OPTIONS = (3..20).to_a.freeze
    DEFAULTS = {
      band_minutes: 30,
      session_song_minutes: 8,
      prep_minutes: 15,
      changeover_minutes: 10,
      break_minutes: 10,
      break_count: 1,
      cleanup_minutes: 15
    }.freeze
    MINUTE_LABELS = {
      prep_minutes: "準備時間",
      changeover_minutes: "転換1回の時間",
      break_minutes: "休憩1回の時間",
      cleanup_minutes: "片付け時間"
    }.freeze
    MAX_MINUTES = 600
    MAX_BREAK_COUNT = 20
    TIME_FORMAT = /\A(\d{1,2}):(\d{2})\z/
    # 出演順の指定は「b<バンドID>」「s<曲ID>」をカンマでつないだ文字列。中身(このイベントの出演枠と過不足なく一致するか)は
    # Events::TimeSchedule が確かめる。ここでは長さだけ抑える。
    MAX_ORDER_TOKENS = 500
    # 休憩の位置の指定。休憩1回ごとに「その休憩の直前の出演枠(b<バンドID> / s<曲ID>[-<回>])」か、
    # 「*」(おまかせ位置) / 「-」(出演枠と出演枠の間に無い位置。おまかせ位置に置き直す) をカンマでつなぐ。
    # 出演枠を基準にするので、出演順を入れ替えても休憩は直前の出演枠についていく。置けるかどうかは Events::TimeSchedule が確かめる。
    BREAK_AUTO = "*".freeze
    BREAK_INVALID = "-".freeze
    BREAK_TOKEN_FORMAT = /\A(?:[bs]\d+(?:-\d)?|\*|-)\z/
    # 演奏メンバーの採用結果は schedule[members][<曲ID>][<パート>][mode|first|second|picks|picks2] と、
    # 曲ごとの演奏回数 schedule[members][<曲ID>][_rounds](1 / 2。「出演順・メンバー」の「交代で2回演奏」)。
    # 曲・パート・候補との照合は Events::TimeScheduleMembers が行う。ここでは形と件数だけ揃える。
    MAX_MEMBER_SONGS = 300
    MAX_MEMBER_PART_KEY = 40
    MAX_MEMBER_PICKS = 50

    attr_reader :start_time, :end_time, :band_minutes, :session_song_minutes, :prep_minutes, :changeover_minutes,
                :break_minutes, :break_count, :cleanup_minutes, :band_overrides, :order, :breaks, :members, :errors

    # イベントに登録済みの開始・終了時刻と既定値で始める。
    def self.initial(event, bands)
      new(bands, start_time: event.event_start_time&.in_time_zone&.strftime("%H:%M"),
                 end_time: event.event_end_time&.in_time_zone&.strftime("%H:%M"), **DEFAULTS)
    end

    # params はフォームの schedule[...](ActionController::Parameters か Hash)。
    def self.from_params(event, bands, params)
      values = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
      values = values.with_indifferent_access
      initial = initial(event, bands)
      attrs = { start_time: values.fetch(:start_time, initial.start_time_text),
                end_time: values.fetch(:end_time, initial.end_time_text),
                band_overrides: values[:band_overrides], order: values[:order], breaks: values[:breaks],
                members: values[:members] }
      DEFAULTS.each_key { |key| attrs[key] = values.fetch(key, DEFAULTS[key]) }
      new(bands, **attrs)
    end

    def initialize(bands, start_time:, end_time:, band_overrides: nil, order: nil, breaks: nil, members: nil, **values)
      @bands = bands
      @errors = []
      @start_time_text = start_time.to_s.strip
      @end_time_text = end_time.to_s.strip
      @start_time = parse_time(@start_time_text, "開始時刻")
      @end_time = parse_time(@end_time_text, "終了時刻")
      if @start_time && @end_time && @end_time <= @start_time
        @errors << "終了時刻は開始時刻より後にしてください。"
      end

      @band_minutes = parse_minutes(values[:band_minutes], "バンド1組の持ち時間", min: 1)
      @session_song_minutes = parse_minutes(values[:session_song_minutes], "セッション1曲の持ち時間", min: 1)
      MINUTE_LABELS.each do |key, label|
        instance_variable_set("@#{key}", parse_minutes(values[key], label, min: 0))
      end
      @break_count = parse_integer(values[:break_count], "休憩回数", min: 0, max: MAX_BREAK_COUNT)
      @band_overrides = parse_band_overrides(band_overrides)
      @order = parse_order(order)
      @breaks = parse_breaks(breaks)
      @members = parse_members(members)
    end

    attr_reader :start_time_text, :end_time_text

    def valid?
      @errors.empty?
    end

    def available_minutes
      end_time - start_time
    end

    def band_minutes_for(band)
      @band_overrides.fetch(band.id, band_minutes)
    end

    def band_override_for(band)
      @band_overrides[band.id]
    end

    def band_overrides?
      @band_overrides.any?
    end

    # 主催者が出演順を指定しているか(指定が無ければ、おまかせ順)。
    def manual_order?
      @order.any?
    end

    # 主催者が位置を指定した休憩があるか(全部「おまかせ位置」なら、従来どおり休憩をすべて自動で置く)。
    def manual_breaks?
      @breaks.any? { |token| token != BREAK_AUTO }
    end

    # ダウンロードのリンクに付けるクエリ(schedule[...])。プレビューと同じ値でExcelを作るために使う。
    def to_params
      params = { start_time: start_time_text, end_time: end_time_text }
      DEFAULTS.each_key { |key| params[key] = public_send(key) }
      params[:band_overrides] = @band_overrides.transform_keys(&:to_s) if @band_overrides.any?
      params[:order] = @order.join(",") if manual_order?
      params[:breaks] = @breaks.join(",") if manual_breaks?
      params[:members] = members_params if @members.any?
      params
    end

    # 一部の値だけ変えた設定(開始・終了時刻・バンドの個別指定・出演順・休憩の位置・演奏メンバーは引き継ぐ)。時間の調整案・出演順の編集で使う。
    def with(changes)
      self.class.new(@bands, **to_params.merge(changes))
    end

    # 設定値の要約。調整案を作った時点の設定と、適用ボタンを押した時点の入力が同じかを確かめるのに使う。
    def fingerprint
      values = to_params.merge(band_overrides: (to_params[:band_overrides] || {}).sort.to_h)
      Digest::SHA256.hexdigest(values.to_json)[0, 16]
    end

    private

    def members_params
      @members.sort.to_h do |song_id, parts|
        [song_id.to_s, parts.sort.to_h do |key, choice|
          next [key, choice.to_s] unless choice.is_a?(Hash)

          [key, choice.compact.transform_values { |value| value.is_a?(Array) ? value.map(&:to_s) : value.to_s }]
        end]
      end
    end

    # 空の選択は捨てる。mode は既知の値だけ、first/second/picks は数字だけ受け取る(候補かどうか・重複は TimeScheduleMembers)。
    def parse_members(raw)
      raw = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
      return {} unless raw.is_a?(Hash)

      parsed = raw.each_with_object({}) do |(song_id, parts), result|
        next unless song_id.to_s.match?(/\A\d+\z/)

        parts = parts.respond_to?(:to_unsafe_h) ? parts.to_unsafe_h : parts
        next unless parts.is_a?(Hash)

        choices = parts.each_with_object({}) do |(key, choice), song_choices|
          key = key.to_s.strip
          if key == TimeScheduleMembers::ROUNDS_KEY
            song_choices[key] = choice.to_i if %w[1 2].include?(choice.to_s.strip)
            next
          end
          choice = choice.respond_to?(:to_unsafe_h) ? choice.to_unsafe_h : choice
          next if key.empty? || key.length > MAX_MEMBER_PART_KEY || !choice.is_a?(Hash)

          choice = choice.stringify_keys
          mode = choice["mode"].to_s
          known = TimeScheduleMembers::MODES + TimeScheduleMembers::LEGACY_MODES
          value = {
            "mode" => (known.include?(mode) ? mode : nil),
            "first" => member_id(choice["first"]),
            "second" => member_id(choice["second"]),
            "picks" => member_ids(choice["picks"]),
            "picks2" => member_ids(choice["picks2"])
          }
          song_choices[key] = value.compact if value.values.any?
        end
        result[song_id.to_i] = choices if choices.any?
      end
      if parsed.size > MAX_MEMBER_SONGS
        @errors << "演奏メンバーの指定が多すぎます。曲を絞って選び直してください。"
        return {}
      end
      parsed
    end

    # チェックボックスの値(配列)。上限を超えた分は捨てる。
    def member_ids(values)
      values = values.values if values.is_a?(Hash)
      return nil unless values.is_a?(Array)

      values.first(MAX_MEMBER_PICKS).map { |value| member_id(value) }.compact.presence
    end

    def member_id(value)
      text = value.to_s.strip
      text.match?(/\A\d+\z/) ? text.to_i : nil
    end

    def parse_time(text, label)
      match = TIME_FORMAT.match(text)
      hours = match && match[1].to_i
      minutes = match && match[2].to_i
      if match.nil? || hours > 23 || minutes > 59
        @errors << "#{label}は「17:00」の形で入力してください。"
        return nil
      end
      hours * 60 + minutes
    end

    def parse_minutes(value, label, min:)
      parse_integer(value, label, min: min, max: MAX_MINUTES, unit: "分")
    end

    def parse_integer(value, label, min:, max:, unit: "")
      text = value.to_s.strip
      number = text.match?(/\A\d+\z/) ? text.to_i : nil
      if number.nil? || number < min || number > max
        @errors << "#{label}は#{min}〜#{max}#{unit}の整数で入力してください。"
        return nil
      end
      number
    end

    def parse_order(raw)
      text = raw.is_a?(Array) ? raw.join(",") : raw.to_s
      tokens = text.split(",").map(&:strip).reject(&:empty?)
      if tokens.size > MAX_ORDER_TOKENS
        @errors << "出演順の指定が長すぎます。おまかせ順に戻してから並べ直してください。"
        return []
      end
      tokens
    end

    # 形の分からない項目は「-」(置き直す休憩)として数に残す。休憩回数との突き合わせは Events::TimeSchedule。
    def parse_breaks(raw)
      text = raw.is_a?(Array) ? raw.join(",") : raw.to_s
      tokens = text.split(",").map(&:strip).reject(&:empty?)
      if tokens.size > MAX_BREAK_COUNT
        @errors << "休憩の位置の指定が多すぎます。「休憩をおまかせ位置に戻す」で戻してから動かしてください。"
        return []
      end
      tokens.map { |token| token.match?(BREAK_TOKEN_FORMAT) ? token : BREAK_INVALID }
    end

    # 空欄は「共通の持ち時間」。このイベントのバンド以外のIDは無視する。
    def parse_band_overrides(raw)
      raw = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
      bands_by_id = @bands.index_by { |band| band.id.to_s }
      raw.each_with_object({}) do |(id, value), overrides|
        band = bands_by_id[id.to_s]
        next if band.nil? || value.to_s.strip.empty?

        minutes = parse_minutes(value, "「#{band.name}」の持ち時間", min: 1)
        overrides[band.id] = minutes if minutes
      end
    end
  end
end
