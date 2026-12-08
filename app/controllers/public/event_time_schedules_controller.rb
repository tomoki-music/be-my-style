# イベント詳細の「タイムスケジュール作成」。時間設定 → 進行表のプレビュー(show) → 同じ設定のExcel(download)。
# 設定値はクエリ(schedule[...])で受け渡すだけで保存せず、イベントの時刻・曲順も書き換えない。
# 出演順を編集した場合も schedule[order] で受け渡し、調整案・元に戻す・Excel まで同じ順番を引き継ぐ。休憩の位置(schedule[breaks])も同じ。
# 同じ曲・パートに複数のエントリーがある曲の採用結果(「出演順・メンバー」の候補のチェック・交代で2回演奏)も
# schedule[members] で受け渡すだけで、エントリーは書き換えない。権限は演奏リストと同じ Customer#can_destroy_event?。
class Public::EventTimeSchedulesController < ApplicationController
  before_action :authenticate_customer!
  before_action :set_event
  before_action :authorize_time_schedule!
  before_action :set_settings
  helper_method :time_schedule_overview

  # adjust=show で「時間の調整案」を出す。apply_plan はその案を適用して再計算する。
  # 案は adjust_base(案を作った時点の設定の要約)と今の入力が同じときだけ適用し、手で設定を変えた後の古い案は適用しない。
  # order_edit は「この順番で再計算」(編集した出演順。空なら設定フォームの順番のまま)、order_reset は「出演順をおまかせに戻す」、
  # breaks_reset は「休憩をおまかせ位置に戻す」(出演順はそのまま)。
  def show
    return unless params[:schedule].present? && @settings.valid?

    apply_order_edit
    return unless @settings.valid?

    @show_adjustments = params[:adjust] == "show"
    apply_adjustment if params[:apply_plan].present?
    @schedule = build_schedule
    @adjustments = Events::TimeScheduleAdjustments.new(@event, @settings, schedule: @schedule) if @show_adjustments
  rescue Events::TimeSchedule::OrderMismatch => e
    order_mismatch(e)
  end

  # 「出演順・メンバー」一覧だけを、編集中の内容(設定フォームの今の値・並べ替え・採用の選択)で描き直す。
  # 時刻・転換・休憩・担当・出演曲数は再計算と同じ処理で出す(画面では「予定時刻」。確定は再計算)。
  def lineup
    return head :bad_request if params[:schedule].blank?
    return render plain: @settings.errors.uniq.join(" "), status: :unprocessable_entity unless @settings.valid?

    @schedule = build_schedule
    @order_notice = nil
    render partial: "order_editor"
  rescue Events::TimeSchedule::OrderMismatch => e
    render plain: e.problems.join(" "), status: :conflict
  end

  def download
    unless @settings.valid?
      flash.now[:alert] = "Excelを作成できませんでした。設定を確認してください。"
      return render :show, status: :unprocessable_entity
    end

    exporter = Events::TimeScheduleXlsx.new(@event, build_schedule)
    send_data exporter.to_stream, type: Events::XlsxFormatting::MIME_TYPE, filename: exporter.filename,
                                  disposition: "attachment"
  rescue Events::TimeSchedule::OrderMismatch => e
    order_mismatch(e)
    render :show, status: :unprocessable_entity
  end

  private

  # 演奏回数を変えた曲があって出演順の指定を合わせたときは、合わせた後の順番を設定にして作り直す
  # (一覧・Excelのリンク・調整案が同じ順番を引き継ぐように)。
  def build_schedule
    schedule = Events::TimeSchedule.new(@event, @settings)
    return schedule unless schedule.order_adapted?

    @settings = @settings.with(order: schedule.order_tokens.join(","))
    @order_notice = "演奏回数を変えた曲に合わせて出演順を直しました（他の出演枠の順番はそのままです）。"
    Events::TimeSchedule.new(@event, @settings)
  end

  # 「出演順・メンバー」の候補名に添える出演状況(今の採用結果から)。
  def time_schedule_overview
    @time_schedule_overview ||= Events::TimeScheduleOverview.new(
      @schedule.members, bands: @event.event_bands.includes(members: :customer).order(:id).to_a
    )
  end

  def apply_order_edit
    if params[:order_reset].present?
      @settings = @settings.with(order: nil)
      @order_notice = "おまかせ順（ドラム → ベース → 元の曲順）に戻して再計算しました。"
    elsif params[:breaks_reset].present?
      @settings = @settings.with(breaks: nil)
      @order_notice = "休憩をおまかせ位置に戻して再計算しました（出演順はそのままです）。"
    elsif params.key?(:order_edit)
      @settings = @settings.with(order: params[:order_edit].to_s) if params[:order_edit].present?
      @order_notice = @settings.manual_breaks? ? "指定した出演順・休憩の位置で再計算しました。" : "指定した出演順で再計算しました。"
    end
    if params[:order_reconciled].present?
      @order_notice = "指定した出演順を今の出演枠に合わせました（無くなった枠を除き、増えた枠は最後に置いています）。順番を確認してください。"
    end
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
