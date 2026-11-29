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

      # manager が管理する Business コミュニティの参加者・プロジェクト参加者か(アクセス停止中を除く)。
      def self.managed_member?(manager, member)
        community_ids = manager.manageable_communities.where(domain_id: Domain.where(name: "business").select(:id)).pluck(:id)
        return false if community_ids.empty?

        suspended_community_ids = CommunityAccessSuspension.where(customer_id: member.id).select(:community_id)
        return true if CommunityCustomer.where(community_id: community_ids, customer_id: member.id)
                                        .where.not(community_id: suspended_community_ids).exists?

        ProjectMember.joins(:project)
                     .where(customer_id: member.id, projects: { community_id: community_ids })
                     .where.not(projects: { community_id: suspended_community_ids })
                     .where.not(project_id: ProjectAccessSuspension.where(customer_id: member.id).select(:project_id))
                     .exists?
      end
    end
  end
end
