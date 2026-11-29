module Chat
  # チャットページの「メンバーからチャットを始める」欄(システム管理者専用)の一覧。
  # 音楽側の会員のうち、管理者が個別チャットを始められる全員を対象にする
  # (相互フォロー・共通コミュニティでは絞らない)。除外条件は DirectChatStartPolicy と同じ
  # 自分自身・退会済み(is_deleted)。表示名で検索でき、ページ単位で読み込む。
  class AdminMemberDirectory
    PER_PAGE = 20

    Result = Struct.new(:customers, :partner_ids_with_room, :query, keyword_init: true)

    def self.call(viewer:, query: nil, page: nil)
      new(viewer, query, page).call
    end

    def initialize(viewer, query, page)
      @viewer = viewer
      @query = query.to_s.strip
      @page = page
    end

    # 管理者以外には何も返さない(画面側の表示条件に頼らず、ここでも止める)。
    def call
      return unless @viewer&.admin?

      customers = scope.page(@page).per(PER_PAGE)
      Result.new(
        customers: customers,
        partner_ids_with_room: DirectChatRoomOpener.partner_ids_with_room(sender: @viewer, recipient_ids: customers.map(&:id)).to_set,
        query: @query
      )
    end

    private

    def scope
      relation = Customer.active
                         .where.not(id: @viewer.id)
                         .where(id: CustomerDomain.joins(:domain).where(domains: { name: "music" }).select(:customer_id))
                         .with_attached_profile_image
                         .order(:name, :id)
      return relation if @query.blank?

      relation.where("customers.name LIKE ?", "%#{Customer.sanitize_sql_like(@query)}%")
    end
  end
end
