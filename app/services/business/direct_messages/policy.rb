module Business
  module DirectMessages
    # NAKAMA の個別メッセージを「始められるか」「送れるか」の判定。画面のボタンとサーバー側の認可は必ずここを通す。
    #
    # 始められる人(管理する側 → 管理対象):
    #   - システム管理者 → NAKAMA の利用者(退会者を除く)
    #   - Business コミュニティのオーナー・運営者(Customer#can_manage_community?。メンバー管理の権限と同じ)
    #       → そのコミュニティの承認済み参加者、またはそのコミュニティのプロジェクトの参加者
    #         (プライベートプロジェクトに招待で参加し、親コミュニティに所属していない人を含む)
    #     ただし、そのコミュニティ・プロジェクトでアクセス停止中の人は管理対象に含めない。
    #   管理対象でない相手とは始められない(NAKAMA にはこれまで個別メッセージが無く、既存の許可ルールも無いため)。
    #   メンバーの側から新しく始めることはできない(返信のみ)。
    #
    # 送れる(会話が有効な)条件: 2人とも退会しておらず、どちらか一方が今もう一方を「始められる」関係にあること。
    #   アクセス停止・退出・運営者からの解除で関係が無くなれば、以後はどちらも送れない(履歴は読める)。
    #   ブロック機能はこのサービスに存在しないため、判定に含めていない。
    class Policy
      def self.can_start?(sender, recipient)
        return false unless usable_pair?(sender, recipient)
        return true if sender.admin?

        managed_member?(sender, recipient)
      end

      def self.can_post?(conversation, customer)
        return false if conversation.blank? || !conversation.participant?(customer)

        partner = conversation.partner_for(customer)
        can_start?(customer, partner) || can_start?(partner, customer)
      end

      def self.usable_pair?(sender, recipient)
        return false if sender.blank? || recipient.blank? || sender.id == recipient.id
        return false unless sender.notifiable? && recipient.notifiable?

        sender.business_eligible? && recipient.business_eligible?
      end

      # sender が今「始められる」相手の一覧(can_start? と同じ条件の SQL 版)。一覧・検索・件数は必ずこの範囲から求める。
      def self.startable_recipients(sender)
        return Customer.none unless sender.present? && sender.notifiable? && sender.business_eligible?

        business_eligible = Customer.where(is_owner: :admin).or(
          Customer.where(id: CustomerDomain.where(domain_id: business_domain_ids).select(:customer_id))
        )
        scope = Customer.notifiable.where(id: business_eligible.select(:id)).where.not(id: sender.id)
        sender.admin? ? scope : scope.where(id: managed_members(sender).select(:id))
      end

      # manager が管理する Business コミュニティの参加者・プロジェクト参加者か(アクセス停止中を除く)。
      def self.managed_member?(manager, member)
        managed_members(manager).exists?(id: member.id)
      end

      def self.managed_members(manager)
        communities = manager.manageable_communities.where(domain_id: business_domain_ids)
        community_ids = communities.pluck(:id)
        return Customer.none if community_ids.empty?

        community_members = CommunityCustomer.where(community_id: community_ids).where(<<~SQL.squish)
          NOT EXISTS (SELECT 1 FROM community_access_suspensions s
                      WHERE s.community_id = community_customers.community_id AND s.customer_id = community_customers.customer_id)
        SQL
        project_members = ProjectMember.joins(:project).where(projects: { community_id: community_ids }).where(<<~SQL.squish)
          NOT EXISTS (SELECT 1 FROM community_access_suspensions s
                      WHERE s.community_id = projects.community_id AND s.customer_id = project_members.customer_id)
          AND NOT EXISTS (SELECT 1 FROM project_access_suspensions ps
                          WHERE ps.project_id = project_members.project_id AND ps.customer_id = project_members.customer_id)
        SQL
        Customer.where(id: community_members.select(:customer_id)).or(Customer.where(id: project_members.select(:customer_id)))
      end

      def self.business_domain_ids
        Domain.where(name: "business").select(:id)
      end
      private_class_method :managed_members, :business_domain_ids
    end
  end
end
