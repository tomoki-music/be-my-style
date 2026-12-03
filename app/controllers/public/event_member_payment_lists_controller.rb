# メンバーリスト(集金用)。金額の確認・編集画面(show)と、その金額での Excel 出力(create)。
# 集金情報を扱うため、画面・出力とも集金チェック票と同じ Customer#can_manage_event_payment_checks? で確認する。
# 出力時は名簿をサーバー側で作り直して送信内容と突き合わせ、編集額はそのダウンロードにだけ使う(何も保存しない)。
class Public::EventMemberPaymentListsController < ApplicationController
  before_action :authenticate_customer!
  before_action :set_event
  before_action :authorize_member_payment_list!

  def show
    @roster = Events::MemberPaymentRoster.new(@event)
    @payment_list = Events::MemberPaymentList.initial(@roster.rows)
  end

  def create
    @roster = Events::MemberPaymentRoster.new(@event)
    @payment_list = Events::MemberPaymentList.from_params(@roster.rows, params)
    unless @payment_list.valid?
      flash.now[:alert] = "Excelを作成できませんでした。入力内容を確認してください。"
      return render :show, status: :unprocessable_entity
    end

    exporter = Events::MemberPaymentListXlsx.new(@event, @payment_list)
    send_data exporter.to_stream, type: Events::XlsxFormatting::MIME_TYPE, filename: exporter.filename,
                                  disposition: "attachment"
  end

  private

  def set_event
    @event = Event.find(params[:event_id])
  end

  def authorize_member_payment_list!
    return if current_customer.can_manage_event_payment_checks?(@event)

    redirect_to public_event_path(@event), alert: "このイベントのメンバーリスト（集金用）を見る権限がありません。"
  end
end
