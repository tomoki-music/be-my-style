module MailDeliverySuppressions
  # 配送通知の専用受信箱を IMAP で読み、前回の続き(UID)から1通ずつ DsnIngestor に渡す。
  # - 読み取り専用(EXAMINE)で開き、本文は BODY.PEEK[] で読む。既読化・移動・削除はしない
  # - 1通取り込むごとに取り込み位置(MailDeliveryInboxCursor#last_uid)を進める。
  #   途中で接続が切れたり EC2 が止まったりしても、次の実行は最後に終えた UID の次から読む
  # - 取り込みは何度やり直しても失敗件数が増えない(DsnIngestor)。そのため「少なくとも1回」読めばよい
  # - 同時に動いた別の実行とは、期限付きの処理中の印(lease)で重ならないようにする。
  #   期限を過ぎて別の実行が引き継いだ後は、古い実行は取り込み位置・印を書き換えずに終える
  # - 配送通知ではない・解析できないメールは数えずに位置を進める(後続の通知は読み続ける)。
  #   通信切断・DB エラーなどは位置を進めずに中断し、次の実行でその通知から再試行する
  # ログには件数・UID・例外のクラス名だけを出す(本文・アドレス・認証情報は出さない)。
  class ImapPoller
    BATCH_SIZE = 200
    LEASE = 10.minutes
    LOG_TAG = "[MailDeliverySuppressions::ImapPoller]".freeze

    class InboxError < StandardError; end

    Result = Struct.new(:status, :fetched, :counts, :last_uid, keyword_init: true) do
      def summary
        (["status=#{status}", "fetched=#{fetched.to_i}"] + counts.to_h.sort.map { |name, count| "#{name}=#{count}" }).join(" ")
      end
    end

    def self.call(**options)
      new(**options).call
    end

    def initialize(config: InboxConfig.from_env, batch_size: BATCH_SIZE)
      @config = config
      @batch_size = batch_size
    end

    def call
      unless @config.configured?
        Rails.logger.info("#{LOG_TAG} 受信箱が未設定のため取り込みません missing=#{@config.missing_keys.join(',')}")
        return Result.new(status: :not_configured, fetched: 0, counts: {})
      end

      cursor = MailDeliveryInboxCursor.for_key(@config.mailbox_key)
      token = cursor.acquire(lease: LEASE)
      if token.nil?
        Rails.logger.info("#{LOG_TAG} 別の取り込みが処理中のため今回は読みません")
        return Result.new(status: :locked, fetched: 0, counts: {}, last_uid: cursor.last_uid)
      end

      poll(cursor, token)
    end

    private

    def poll(cursor, token)
      counts = Hash.new(0)
      fetched = 0
      imap = nil
      imap = @config.connect
      imap.examine(@config.mailbox)
      align_uidvalidity!(cursor, token, imap)

      uids = mailbox_known_empty?(imap) ? [] : pending_uids(imap, cursor.last_uid)
      uids.each do |uid|
        raw = fetch_raw(imap, uid)
        # 一覧の取得後に消えたメール(他の人の操作など)は飛ばす。
        DsnIngestor.call(raw).each { |result| counts[result.outcome] += 1 } if raw
        fetched += 1
        cursor.advance!(token, uid, lease: LEASE)
      end

      result = Result.new(status: :ok, fetched: fetched, counts: counts, last_uid: cursor.last_uid)
      cursor.finish!(token, result.summary)
      Rails.logger.info("#{LOG_TAG} #{result.summary} last_uid=#{cursor.last_uid}")
      result
    rescue MailDeliveryInboxCursor::LeaseLost
      # 処理期限を過ぎて別の実行が引き継いだ。取り込み位置・処理中の印・結果は新しい実行のものなので、何も書かずに終える。
      # ここまでに取り込んだ通知は、新しい実行が読み直しても件数は増えない。
      Rails.logger.warn("#{LOG_TAG} 処理期限を過ぎて別の実行が引き継いだため終了します fetched=#{fetched}")
      Result.new(status: :lease_lost, fetched: fetched, counts: counts, last_uid: nil)
    rescue StandardError => e
      result = Result.new(status: :error, fetched: fetched, counts: counts, last_uid: cursor.reload.last_uid)
      cursor.fail!(token, e.class.name, result.summary)
      # 例外の文言はサーバーの応答を含みうるため出さない。
      Rails.logger.error("#{LOG_TAG} 取り込みを中断しました(次回は last_uid の次から再開) error=#{e.class.name} " \
                         "#{result.summary} last_uid=#{result.last_uid}")
      result
    ensure
      close(imap)
    end

    # UIDVALIDITY が変わった(受信箱が作り直された等)ときは UID を最初から読み直す。取り込み直しても件数は増えない。
    def align_uidvalidity!(cursor, token, imap)
      uidvalidity = Array(imap.responses["UIDVALIDITY"]).last
      raise InboxError, "UIDVALIDITY を取得できませんでした" if uidvalidity.nil?
      return if cursor.uidvalidity == uidvalidity

      Rails.logger.info("#{LOG_TAG} UIDVALIDITY が変わったため最初から読み直します") if cursor.uidvalidity
      cursor.reset_for_uidvalidity!(token, uidvalidity)
    end

    # EXAMINE の応答で EXISTS=0 が明示されたときだけ空とみなし、範囲検索を省く(XServer は空の箱への "1:*" を NO で拒否する)。
    # EXISTS が返らなかったときは空と決めつけず、通常どおり検索する(検索が失敗すれば error)。
    # examine は応答の記録を消してから送るため、ここで見える EXISTS は今回の EXAMINE への応答。
    def mailbox_known_empty?(imap)
      Array(imap.responses["EXISTS"]).last == 0
    end

    # "N:*" は N より大きい UID が無くても最大の UID を返すため、last_uid 以下を除く。
    # XServer はメールがあっても "UID N:*" を NO で拒否することがあるため、その場合だけ同じ接続で ALL に切り替える
    # (ALL も失敗すれば例外のまま error にし、位置は進めない)。
    def pending_uids(imap, last_uid)
      uids = begin
        imap.uid_search(["UID", "#{last_uid + 1}:*"])
      rescue Net::IMAP::NoResponseError
        Rails.logger.info("#{LOG_TAG} UID の範囲検索が拒否されたため ALL で検索します")
        imap.uid_search(["ALL"])
      end
      Array(uids).select { |uid| uid > last_uid }.sort.first(@batch_size)
    end

    def fetch_raw(imap, uid)
      data = Array(imap.uid_fetch(uid, "BODY.PEEK[]")).find { |item| item.attr["UID"].nil? || item.attr["UID"] == uid }
      data&.attr&.fetch("BODY[]", nil)
    end

    def close(imap)
      return if imap.nil?

      begin
        imap.logout unless imap.disconnected?
      rescue StandardError
        nil
      end
      begin
        imap.disconnect unless imap.disconnected?
      rescue StandardError
        nil
      end
    end
  end
end
