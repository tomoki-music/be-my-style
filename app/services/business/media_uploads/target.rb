module Business
  module MediaUploads
    # 動画・音声のアップロードを受け付ける添付先(投稿の宛先)を探し、その人がそこへ投稿できるかを確かめる。
    # 投稿の送信(Business::CommunityPostsController / ProjectChatsController / DirectMessagePostsController)と同じ判定にそろえる。
    # 投稿できない・存在しない・ドメインが違う場合は nil(存在の有無を区別しない)。
    #   type: "community"(コミュニティの会話) / "project_thread"(スレッド) / "direct_conversation"(個別メッセージ)
    module Target
      module_function

      def resolve(customer:, domain:, type:, id:)
        return if customer.blank? || id.blank?

        case type.to_s
        when "community" then postable_community(customer, domain, id)
        when "project_thread" then postable_project_thread(customer, domain, id)
        when "direct_conversation" then postable_direct_conversation(customer, id)
        end
      end

      # 画面(入力欄)からアップロード先に渡す種類。
      def param_type(target)
        case target
        when Community then "community"
        when ProjectThread then "project_thread"
        when BusinessDirectConversation then "direct_conversation"
        end
      end

      def postable_community(customer, domain, id)
        community = Community.find_by(id: id, domain_id: domain&.id)
        return unless community && customer.business_community_participant?(community)
        return unless customer.can_post_community_announcement?(community)
        return unless customer.has_feature?(:business_community_post_create, community: community)

        community
      end

      def postable_project_thread(customer, domain, id)
        thread = ProjectThread.find_by(id: id)
        project = thread&.project
        return unless project && Project.in_domain(domain).exists?(id: project.id)
        return unless customer.business_project_participant?(project)

        thread
      end

      def postable_direct_conversation(customer, id)
        conversation = BusinessDirectConversation.find_by(id: id)
        return unless conversation&.participant?(customer)
        return unless Business::DirectMessages::Policy.can_post?(conversation, customer)

        conversation
      end
    end
  end
end
