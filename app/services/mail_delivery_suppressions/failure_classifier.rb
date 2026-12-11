module MailDeliverySuppressions
  # 配送通知の1宛先分(Action と Status)を、停止判定に数えるかどうかに分ける。
  # 数えるのは「最終失敗(Action: failed)」かつ「宛先側の理由と特定できる Status(下表)」だけ。
  # - delayed / relayed / delivered / expanded は配送途中・成功のため数えない
  # - 4.x.x(一時的な失敗・期限切れ)は相手サーバーの一時障害か判別できないため数えない
  # - 5.1.x を一括では数えない。5.1.0/5.1.2/5.1.4/5.1.10 は宛先の誤りか相手側 DNS・経路の問題か判別できず、
  #   5.1.7/5.1.8 は送信者アドレス(BeMyStyle 側)の問題のため数えない
  # - 5.4.4(経路が見つからない)は DNS の一時障害でも出るため数えない
  # - 5.7.x(ポリシー・認証・迷惑メール判定)、5.3.x、5.5.x、5.6.x などは送信側・経路側の問題でも起きるため数えない
  # - Status が無い・読めない通知は理由不明として数えない
  class FailureClassifier
    RECIPIENT_STATUS_CODES = {
      "5.1.1" => "宛先のメールアドレスが存在しない",
      "5.1.3" => "宛先アドレスの形式が正しくない",
      "5.1.6" => "宛先のメールボックスが移動済み",
      "5.2.1" => "宛先のメールボックスが無効",
      "5.2.2" => "宛先のメールボックスが満杯"
    }.freeze

    def self.counted?(action:, status:)
      action.to_s.downcase == "failed" && RECIPIENT_STATUS_CODES.key?(status.to_s)
    end

    def self.label_for(status)
      RECIPIENT_STATUS_CODES.fetch(status.to_s, "宛先側のエラー")
    end
  end
end
