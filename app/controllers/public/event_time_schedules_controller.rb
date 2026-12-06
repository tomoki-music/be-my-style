# イベント詳細の「タイムスケジュール作成」。時間設定 → 進行表のプレビュー(show) → 同じ設定のExcel(download)。
# 設定値はクエリ(schedule[...])で受け渡すだけで保存せず、イベントの時刻・曲順も書き換えない。
# 権限は演奏リストと同じ Customer#can_destroy_event?。
class Public::EventTimeSchedulesController < ApplicationController
  before_action :authenticate_customer!
  before_action :set_event
  before_action :authorize_time_schedule!
  before_action :set_settings

  # adjust=show で「時間の調整案」を出す。apply_plan はその案を適用して再計算する。
  # 案は adjust_base(案を作った時点の設定の要約)と今の入力が同じときだけ適用し、手で設定を変えた後の古い案は適用しない。
  def show
    return unless params[:schedule].present? && @settings.valid?

    @show_adjustments = params[:adjust] == "show"
    apply_adjustment if params[:apply_plan].present?
    @schedule = Events::TimeSchedule.new(@event, @settings)
    @adjustments = Events::TimeScheduleAdjustments.new(@event, @settings, schedule: @schedule) if @show_adjustments
  end

  def download
    unless @settings.valid?
      flash.now[:alert] = "Excelを作成できませんでした。設定を確認してください。"
      return render :show, status: :unprocessable_entity
    end

    exporter = Events::TimeScheduleXlsx.new(@event, Events::TimeSchedule.new(@event, @settings))
    send_data exporter.to_stream, type: Events::XlsxFormatting::MIME_TYPE, filename: exporter.filename,
                                  disposition: "attachment"
  end

  private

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
