# イベント詳細の「タイムスケジュール作成」。時間設定 → 進行表のプレビュー(show) → 同じ設定のExcel(download)。
# 設定値はクエリ(schedule[...])で受け渡すだけで保存せず、イベントの時刻・曲順も書き換えない。
# 出演順を編集した場合も schedule[order] で受け渡し、調整案・元に戻す・Excel まで同じ順番を引き継ぐ。
# 権限は演奏リストと同じ Customer#can_destroy_event?。
class Public::EventTimeSchedulesController < ApplicationController
  before_action :authenticate_customer!
  before_action :set_event
  before_action :authorize_time_schedule!
  before_action :set_settings

  # adjust=show で「時間の調整案」を出す。apply_plan はその案を適用して再計算する。
  # 案は adjust_base(案を作った時点の設定の要約)と今の入力が同じときだけ適用し、手で設定を変えた後の古い案は適用しない。
  # order_edit は「この順番で再計算」(編集した出演順)、order_reset は「おまかせ順に戻す」。
  def show
    return unless params[:schedule].present? && @settings.valid?

    apply_order_edit
    return unless @settings.valid?

    @show_adjustments = params[:adjust] == "show"
    apply_adjustment if params[:apply_plan].present?
    @schedule = Events::TimeSchedule.new(@event, @settings)
    @adjustments = Events::TimeScheduleAdjustments.new(@event, @settings, schedule: @schedule) if @show_adjustments
  rescue Events::TimeSchedule::OrderMismatch => e
    order_mismatch(e)
  end

  def download
    unless @settings.valid?
      flash.now[:alert] = "Excelを作成できませんでした。設定を確認してください。"
      return render :show, status: :unprocessable_entity
    end

    exporter = Events::TimeScheduleXlsx.new(@event, Events::TimeSchedule.new(@event, @settings))
    send_data exporter.to_stream, type: Events::XlsxFormatting::MIME_TYPE, filename: exporter.filename,
                                  disposition: "attachment"
  rescue Events::TimeSchedule::OrderMismatch => e
    order_mismatch(e)
    render :show, status: :unprocessable_entity
  end

  private

  def apply_order_edit
    if params[:order_reset].present?
      @settings = @settings.with(order: nil)
      @order_notice = "おまかせ順（ドラム → ベース → 元の曲順）に戻して再計算しました。"
    elsif params[:order_edit].present?
      @settings = @settings.with(order: params[:order_edit].to_s)
      @order_notice = "指定した出演順で再計算しました。"
    end
    if params[:order_reconciled].present?
      @order_notice = "指定した出演順を今の出演枠に合わせました（無くなった枠を除き、増えた枠は最後に置いています）。順番を確認してください。"
    end
    @order_editor_open = @order_notice.present?
  end

  # 指定された出演順が今の出演枠と合わないときは進行表もExcelも作らず、ずれと直し方を出す。
  def order_mismatch(error)
    @schedule = nil
    @adjustments = nil
    @applied_plan = nil
    @order_problems = error.problems
    @reconciled_order = error.reconciled_order
  end

  def apply_adjustment
    plan = Events::TimeScheduleAdjustments.new(@event, @settings).plan(params[:apply_plan]) if params[:adjust_base] == @settings.fingerprint
    if plan.nil?
      @adjustment_notice = "設定が変わっていたため、調整案は適用していません。今の設定で計算し直した調整案を表示しています。"
      @show_adjustments = true
      return
    end

    @previous_settings = @settings
    @applied_plan = plan
    @settings = plan.settings
  end

  def set_event
    @event = Event.find(params[:event_id])
  end

  def authorize_time_schedule!
    return if current_customer.can_destroy_event?(@event)

    redirect_to public_event_path(@event), alert: "このイベントのタイムスケジュールは作成できません。"
  end

  def set_settings
    @bands = @event.event_bands.order(:id).to_a
    @settings =
      if params[:schedule].present?
        Events::TimeScheduleSettings.from_params(@event, @bands, params.require(:schedule))
      else
        Events::TimeScheduleSettings.initial(@event, @bands)
      end
  end
end
