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

    attr_reader :start_time, :end_time, :band_minutes, :session_song_minutes, :prep_minutes, :changeover_minutes,
                :break_minutes, :break_count, :cleanup_minutes, :band_overrides, :order, :errors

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
                band_overrides: values[:band_overrides], order: values[:order] }
      DEFAULTS.each_key { |key| attrs[key] = values.fetch(key, DEFAULTS[key]) }
      new(bands, **attrs)
    end

    def initialize(bands, start_time:, end_time:, band_overrides: nil, order: nil, **values)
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

    # ダウンロードのリンクに付けるクエリ(schedule[...])。プレビューと同じ値でExcelを作るために使う。
    def to_params
      params = { start_time: start_time_text, end_time: end_time_text }
      DEFAULTS.each_key { |key| params[key] = public_send(key) }
      params[:band_overrides] = @band_overrides.transform_keys(&:to_s) if @band_overrides.any?
      params[:order] = @order.join(",") if manual_order?
      params
    end

    # 一部の値だけ変えた設定(開始・終了時刻・バンドの個別指定・出演順は引き継ぐ)。時間の調整案・出演順の編集で使う。
    def with(changes)
      self.class.new(@bands, **to_params.merge(changes))
    end

    # 設定値の要約。調整案を作った時点の設定と、適用ボタンを押した時点の入力が同じかを確かめるのに使う。
    def fingerprint
      values = to_params.merge(band_overrides: (to_params[:band_overrides] || {}).sort.to_h)
      Digest::SHA256.hexdigest(values.to_json)[0, 16]
    end

    private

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
