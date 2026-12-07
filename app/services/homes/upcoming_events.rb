module Homes
  # ログイン後ホーム(/)の「イベント」欄。音楽側のイベント一覧(Public::EventsController#index)と同じ範囲を出す。
  #
  #   公開範囲: イベントに公開範囲・限定公開の設定は無く、一覧・詳細ともログインしていれば全件見られる。
  #             ホームもログイン後だけ描画し、未ログインのトップ(guest_top)では取得しない。
  #   開催日時: 一覧の「開催予定」(status=upcoming)・コミュニティ詳細の「開催予定のイベント」と同じ
  #             Event.upcoming_or_ongoing(終了時刻が現在より後 = 開催中を含む)。
  #   並び順  : 開始が近い順。同じ開始時刻は id 順にして、表示のたびに入れ替わらないようにする。
  class UpcomingEvents
    LIMIT = 5

    def self.call(now: Time.current)
      Event.upcoming_or_ongoing(now)
        .order(:event_start_time, :id)
        .includes(:customer, :community, { event_communities: :community }, { songs: :join_parts })
        .with_attached_event_image
        .limit(LIMIT)
        .to_a
    end
  end
end
