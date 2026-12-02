class OnboardingsController < ApplicationController
  include BusinessReturnPath

  before_action :authenticate_customer!
  before_action :set_domain
  before_action :set_invited_flow

  def step1
    @step = 1
  end

  # 招待用URL・招待リンクから登録した人には、ほかのコミュニティを探して参加するこのステップを出さない
  # (招待先へは完了時に案内する)。直接開いたときも次のステップへ移す。
  def step2
    return redirect_to(onboarding_step3_path) if @invited_flow

    @step = 2

    @communities = Community
      .where(domain_id: @current_domain.id)

    @my_permits = current_customer.permits.pluck(:community_id)
  end

  def step3
    @step = @invited_flow ? 2 : 3
    session[:onboarding_activity_pending] = true
  end

  def complete
    current_customer.update(onboarding_done: true)

    if current_customer.business_user?
      # 招待用URLから登録した人は招待先へ、ログイン前に開こうとした Business の画面があればそこへ戻す。
      redirect_to business_path_after_onboarding(current_customer)
    else
      redirect_to root_path
    end
  end

  private

  # 招待を引き継いで登録した NAKAMA の会員のオンボーディング(コミュニティ探索を省き、2ステップにする)。
  # 招待先は会員に記録しているため、確認メールを別のブラウザで開いた場合も同じ判定になる。
  def set_invited_flow
    @invited_flow = current_customer.business_user? && !current_customer.onboarding_done? &&
      Business::SignupInvitations::Pending.valid?(current_customer)
    @total_steps = @invited_flow ? 2 : 3
  end

  def set_domain
    @current_domain =
      if current_customer.business_user?
        current_domain_business
      else
        current_domain_music
      end
  end
end