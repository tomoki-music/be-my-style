module Business
  module SignupInvitations
    # 招待用URL・招待リンクから登録した人の招待が、いまも有効か(記録は消さずに確かめるだけ)。
    # オンボーディングで「コミュニティを探して参加する」ステップを省くかどうかに使う。招待先への案内・参加の成立は、
    # これまでどおりオンボーディング完了時の Take が行う(期限・無効化・削除・アクセス停止の判定と、到達後に再転送しない処理を含む)。
    #
    # 有効とみなすもの:
    #   - 期限内の記録があり、招待先のコミュニティ・(通常公開・限定公開の)プロジェクトが存在する
    #   - プライベートプロジェクトの招待リンクは、無効化・再発行されておらず(リンクの期限切れは Take と同じく許す)、
    #     そのプロジェクト・親コミュニティでアクセス停止されていない
    # 招待先のコミュニティ・親コミュニティでアクセス停止されている人は、通常のオンボーディングにする。
    module Pending
      module_function

      def valid?(customer, now: Time.current)
        return false if customer.blank?

        invitation = BusinessSignupInvitation.find_by(customer_id: customer.id)
        return false if invitation.nil? || invitation.expired?(now)
        return valid_project_link?(customer, invitation.project_invitation_link, now) if invitation.project_invitation_link_id.present?

        record = Target.find(invitation.target_type, invitation.target_id)
        return false if record.nil?

        community = record.is_a?(Project) ? record.community : record
        !customer.business_community_suspended?(community)
      end

      def valid_project_link?(customer, link, now)
        return false if link.nil? || !%i[active expired].include?(link.status(now))

        project = link.project
        !customer.business_project_suspended?(project) && !customer.business_community_suspended?(project.community)
      end
    end
  end
end
