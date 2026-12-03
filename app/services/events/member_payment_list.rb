module Events
  # 「メンバーリスト（集金用）」の確認画面で入力された金額を、名簿(MemberPaymentRoster)と突き合わせて
  # 1人ごとの請求額にする。結果はそのダウンロード専用で、イベントの参加費設定や集金チェック票の記録は変えない。
  #
  # 入力(params):
  #   waive_session_for_both: "1" なら、バンドとセッションの両方に出る人のセッション請求額を0円にする
  #   band_fee:   バンド参加費の共通額(画面で各行に反映するための値。請求額の計算には各行の値を使う)
  #   rows: { "<名簿のkey>" => { band_fee:, session_fee: } }
  #
  # 金額は0以上の整数だけを受け付ける。未入力(空欄)は0円とは区別し、請求対象の区分で空欄ならエラーにする。
  # 名簿と送信された行が一致しない(画面を開いた後に参加者が変わった・別イベントの行が混じった)場合もエラー。
  class MemberPaymentList
    MAX_AMOUNT = 1_000_000
    AMOUNT_FORMAT = /\A\d+\z/

    Line = Struct.new(:row, :band_charge, :session_charge, :session_waived, keyword_init: true) do
      delegate :key, :name, :kind, :kind_label, :band_names, :band?, :session?, :both?, :session_default_fee, to: :row

      def total_charge
        band_charge.to_i + session_charge.to_i
      end
    end

    attr_reader :rows, :band_fee_input, :errors

    def self.initial(rows)
      new(rows, waive_session_for_both: true, band_fee: "", inputs: nil)
    end

    def self.from_params(rows, params)
      params = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
      params = params.with_indifferent_access
      raw_rows = params[:rows]
      raw_rows = raw_rows.respond_to?(:to_unsafe_h) ? raw_rows.to_unsafe_h : raw_rows
      new(rows,
          waive_session_for_both: ActiveModel::Type::Boolean.new.cast(params[:waive_session_for_both]) == true,
          band_fee: params[:band_fee].to_s,
          inputs: raw_rows.is_a?(Hash) ? raw_rows.to_h.transform_keys(&:to_s) : nil)
    end

    def initialize(rows, waive_session_for_both:, band_fee:, inputs:)
      @rows = rows
      @waive_session_for_both = waive_session_for_both
      @band_fee_input = band_fee.to_s
      @inputs = inputs
      @errors = []
    end

    def waive_session_for_both?
      @waive_session_for_both
    end

    # 画面に出す初期値・入力値。未送信(初期表示)なら、セッションは参加費計算の額・バンドは空欄。
    def band_input_for(row)
      return input_value(row, "band_fee") if @inputs

      ""
    end

    def session_input_for(row)
      return input_value(row, "session_fee") if @inputs

      row.session_default_fee.to_s
    end

    def valid?
      @errors = []
      @lines = nil
      validate_rows_match!
      lines if @errors.empty?
      @errors.empty?
    end

    def lines
      @lines ||= rows.map { |row| build_line(row) }
    end

    def band_total
      lines.sum { |line| line.band_charge.to_i }
    end

    def session_total
      lines.sum { |line| line.session_charge.to_i }
    end

    def grand_total
      lines.sum(&:total_charge)
    end

    private

    def input_value(row, field)
      value = (@inputs || {})[row.key]
      value = value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h : value
      value.is_a?(Hash) ? value.with_indifferent_access[field].to_s : ""
    end

    def validate_rows_match!
      if @inputs.nil?
        @errors << "金額の入力内容がありません。画面を開き直してください。"
        return
      end

      expected = rows.map(&:key).sort
      return if @inputs.keys.sort == expected

      @errors << "画面を開いた後に参加メンバーが変わったため出力できませんでした。画面を開き直して金額を確認してください。"
    end

    def build_line(row)
      band_charge = row.band? ? parse_amount(row, "band_fee", "バンド参加費") : nil
      waived = row.both? && waive_session_for_both?
      session_charge =
        if !row.session? then nil
        elsif waived then 0
        else parse_amount(row, "session_fee", "セッション参加費")
        end
      Line.new(row: row, band_charge: band_charge, session_charge: session_charge, session_waived: waived)
    end

    def parse_amount(row, field, label)
      raw = input_value(row, field).unicode_normalize(:nfkc).strip
      if raw.empty?
        @errors << "#{row.name}さんの#{label}が未入力です（無料の場合は 0 を入力してください）。"
        return nil
      end
      unless raw.match?(AMOUNT_FORMAT) && raw.to_i <= MAX_AMOUNT
        @errors << "#{row.name}さんの#{label}は 0〜#{MAX_AMOUNT.to_s(:delimited)} の整数（円）で入力してください。"
        return nil
      end

      raw.to_i
    end
  end
end
