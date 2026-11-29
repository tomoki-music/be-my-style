class Public::MatchingsController < ApplicationController
  before_action :authenticate_customer!
  include MatchingIndex
  before_action :matching_index, only: [:index]

  def index
    @customer = Customer.find(current_customer.id)
    # システム管理者だけに返る(それ以外は nil)。一覧を出すだけで会話は作らない。
    @member_directory = Chat::AdminMemberDirectory.call(viewer: current_customer, query: params[:member_q], page: params[:member_page])
  end
end
