# 配送通知の受信箱(IMAP)をどこまで取り込んだか。1受信箱 = 1行(mailbox_key で一意)。
# last_uid は「取り込みを終えた最後の UID」。1通取り込むごとに進めるため、途中で接続が切れても次回はその続きから読む。
# 同じ通知を2回取り込んでも失敗件数は増えない(MailDeliveryFailure の一意制約)ので、少なくとも1回は取り込めばよい。
# UIDVALIDITY が変わったら UID の意味が変わるため、最初から読み直す。
class MailDeliveryInboxCursor < ApplicationRecord
  class LeaseLost < StandardError; end

  def self.for_key(mailbox_key)
    find_or_create_by!(mailbox_key: mailbox_key)
  rescue ActiveRecord::RecordNotUnique
    find_by!(mailbox_key: mailbox_key)
  end

  # 期限付きで処理中の印を取る。取れたら token、別の実行が処理中なら nil。
  def acquire(lease:, now: Time.current)
    token = SecureRandom.hex(16)
    acquired = self.class.where(id: id)
                   .where("locked_until IS NULL OR locked_until < ?", now)
                   .update_all(locked_until: now + lease, lock_token: token, last_polled_at: now, updated_at: now)
    return nil unless acquired == 1

    reload
    token
  end

  def reset_for_uidvalidity!(token, uidvalidity)
    update_owned!(token, uidvalidity: uidvalidity, last_uid: 0)
  end

  # 1通の取り込みを終えたら呼ぶ。処理中の印も延長する。
  def advance!(token, uid, lease:, now: Time.current)
    update_owned!(token, last_uid: uid, locked_until: now + lease)
  end

  def finish!(token, result, now: Time.current)
    update_owned!(token, last_succeeded_at: now, last_error_class: nil, last_result: result, locked_until: nil, lock_token: nil)
  end

  def fail!(token, error_class, result)
    update_owned!(token, last_error_class: error_class, last_result: result, locked_until: nil, lock_token: nil)
  rescue LeaseLost
    nil
  end

  private

  # 自分が印を持っている間だけ更新する(期限切れで別の実行に移っていたら LeaseLost)。
  def update_owned!(token, attributes)
    updated = self.class.where(id: id, lock_token: token).update_all(attributes.merge(updated_at: Time.current))
    raise LeaseLost, "受信箱の処理中の印が別の実行に移りました" unless updated == 1

    reload
  end
end
