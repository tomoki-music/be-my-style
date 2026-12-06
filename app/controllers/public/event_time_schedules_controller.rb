# イベント詳細の「タイムスケジュール作成」。時間設定 → 進行表のプレビュー(show) → 同じ設定のExcel(download)。
# 設定値はクエリ(schedule[...])で受け渡すだけで保存せず、イベントの時刻・曲順も書き換えない。
# 権限は演奏リストと同じ Customer#can_destroy_event?。
class Public::EventTimeSchedulesController < ApplicationController
  before_action :authenticate_customer!
  before_action :set_event
  before_action :authorize_time_schedule!
  before_action :set_settings

  def show
    @schedule = Events::TimeSchedule.new(@event, @settings) if params[:schedule].present? && @settings.valid?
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
