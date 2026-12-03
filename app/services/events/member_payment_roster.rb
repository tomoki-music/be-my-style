module Events
  # 「メンバーリスト（集金用）」の名簿。セッション参加者とバンド出演枠の固定メンバーを1人1行にまとめる。
  #
  # - 会員は会員IDでまとめる(複数曲・複数パート・複数バンドでも1行)。複数バンドならバンド名を併記する。
  # - セッション参加者は Event#join_members (イベント詳細の「参加メンバー」・集金チェック票と同じ)。
  #   両方に出る会員はその並びと表示名(Customer#name)を使い、バンドだけの会員は後ろに並べる。
  # - 会員IDのない表示名だけの出演者(ゲスト)は、同姓同名の別人を取りこぼさないよう名前では統合せず、
  #   バンド枠の担当1件ごとに1行にする。どの担当か分かるよう、バンド名にパートを添える。
  # - 退会済み会員の担当は名前を出せず請求先にもならないため載せない(参加メンバー欄と同じ扱い)。
  # - セッション参加費の初期値は集金チェック票と同じ Event#participant_remaining_fee_for(会員特典の適用込み)。
  #   バンド参加費の設定はイベントに無いため初期値を持たない(確認画面で入力する)。
  class MemberPaymentRoster
    Row = Struct.new(:key, :name, :band_names, :session_default_fee, keyword_init: true) do
      def band?
        band_names.any?
      end

      def session?
        !session_default_fee.nil?
      end

      def both?
        band? && session?
      end

      def kind
        return :both if both?

        band? ? :band : :session
      end

      def kind_label
        KIND_LABELS.fetch(kind)
      end
    end

    KIND_LABELS = { band: "バンド", session: "セッション", both: "両方" }.freeze

    def self.call(event)
      new(event).rows
    end

    def initialize(event)
      @event = event
    end

    def rows
      @rows ||= session_rows + band_only_rows + guest_rows
    end

    def band?
      rows.any?(&:band?)
    end

    private

    def session_rows
      @event.join_members.map do |customer|
        Row.new(key: "c#{customer.id}", name: customer.name, band_names: band_names_by_customer_id.fetch(customer.id, []),
                session_default_fee: @event.participant_remaining_fee_for(customer))
      end
    end

    def band_only_rows
      session_ids = @event.join_members.map(&:id).to_set
      band_customers.reject { |customer| session_ids.include?(customer.id) }.map do |customer|
        Row.new(key: "c#{customer.id}", name: customer.name, band_names: band_names_by_customer_id.fetch(customer.id),
                session_default_fee: nil)
      end
    end

    def guest_rows
      bands.flat_map do |band|
        band.ordered_members.select { |member| member.customer_id.nil? && member.display_name.present? }.map do |member|
          Row.new(key: "g#{member.id}", name: member.display_name, band_names: ["#{band.name}（#{member.part_name}）"],
                  session_default_fee: nil)
        end
      end
    end

    def bands
      @bands ||= @event.event_bands.includes(members: :customer).to_a
    end

    # 出演枠に会員として登録されている現役会員。最初に出てくるバンド・パートの順に並べる。
    def band_customers
      @band_customers ||= bands.flat_map(&:ordered_members).select(&:customer_member?).map(&:customer).uniq(&:id)
    end

    def band_names_by_customer_id
      @band_names_by_customer_id ||= bands.each_with_object({}) do |band, names|
        band.ordered_members.select(&:customer_member?).each do |member|
          list = (names[member.customer_id] ||= [])
          list << band.name unless list.include?(band.name)
        end
      end
    end
  end
end
