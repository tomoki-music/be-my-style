module Business
  module DirectMessages
    # 「メッセージ（個別）」の入口に出す一覧。
    #   conversations: 本人が参加していて、メッセージのある会話(送信できなくなった会話も、履歴を読めるよう残す)。
    #   recipients   : 今「始められる」相手(Policy.startable_recipients)のうち、conversations に出ていない人。同じ人は二重に出さない。
    # 名前の検索・件数・ページ分割もこの範囲の中だけで行い、権限の無い人の存在を知らせない。
    class Inbox
      PER_PAGE = 20
      MAX_QUERY_LENGTH = 50

      attr_reader :query

      def initialize(customer, query: nil, conversations_page: nil, recipients_page: nil)
        @customer = customer
        @query = query.to_s.strip.first(MAX_QUERY_LENGTH)
        @conversations_page = conversations_page
        @recipients_page = recipients_page
      end

      def conversations
        @conversations ||= begin
          scope = active_conversations
          if query.present?
            # 退会した相手は画面でも名前を出さないため、名前では見つからないようにする。
            matched = with_name(Customer.notifiable).select(:id)
            scope = scope.where(customer_low_id: @customer.id, customer_high_id: matched)
              .or(scope.where(customer_high_id: @customer.id, customer_low_id: matched))
          end
          scope.includes(customer_low: { profile_image_attachment: :blob }, customer_high: { profile_image_attachment: :blob })
            .order(last_message_at: :desc, id: :desc).page(@conversations_page).per(PER_PAGE)
        end
      end

      def recipients
        @recipients ||= with_name(startable)
          .where.not(id: active_conversations.where(customer_low_id: @customer.id).select(:customer_high_id))
          .where.not(id: active_conversations.where(customer_high_id: @customer.id).select(:customer_low_id))
          .includes(profile_image_attachment: :blob)
          .order(:name, :id).page(@recipients_page).per(PER_PAGE)
      end

      # 新しく始められる相手が1人でもいるか(返信だけのメンバーには、相手の一覧そのものを出さない)。
      def can_start_any?
        return @can_start_any if defined?(@can_start_any)

        @can_start_any = startable.exists?
      end

      private

      def startable
        @startable ||= Policy.startable_recipients(@customer)
      end

      def active_conversations
        BusinessDirectConversation.for_customer(@customer).where.not(last_message_at: nil)
      end

      def with_name(scope)
        return scope if query.blank?

        scope.where("LOWER(customers.name) LIKE ?", "%#{ActiveRecord::Base.sanitize_sql_like(query.downcase)}%")
      end
    end
  end
end
