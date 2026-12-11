require "socket"

# 手元(127.0.0.1)だけで動く最小限の IMAP サーバー。Net::IMAP の実際の通信(LOGIN・EXAMINE・UID SEARCH・UID FETCH・LOGOUT)
# を通して ImapPoller を確かめるために使う。外部・本番のメールボックスには接続しない。
# - messages は UID 昇順で持つ。読み取り専用で、メールを消したり既読にしたりする命令には応じない(受けたら記録する)
# - drop_after_fetches: その回数の UID FETCH に答えた後、次の UID FETCH で接続を切る(通信切断の再現)
# - reject_range_search_when_empty!: 空の受信箱への UID 範囲検索("N:*")を NO で拒否する(本番 XServer で確認した挙動)
# - omit_exists!: EXAMINE の応答に EXISTS を含めない(件数を取得できない状態の再現)
# - reject_range_search!: メールの有無にかかわらず UID 範囲検索を NO で拒否する(本番 XServer で確認した挙動)
# - reject_all_search!: UID SEARCH ALL も NO で拒否する
class FakeImapServer
  attr_reader :port, :commands

  def initialize(uidvalidity: 1001)
    @uidvalidity = uidvalidity
    @messages = []
    @commands = []
    @fetches = 0
    @drop_after_fetches = nil
    @reject_range_search_when_empty = false
    @omit_exists = false
    @reject_range_search = false
    @reject_all_search = false
    @mutex = Mutex.new
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @thread = Thread.new { accept_loop }
  end

  def drop_after_fetches=(count)
    @mutex.synchronize do
      @fetches = 0
      @drop_after_fetches = count
    end
  end

  def reject_range_search_when_empty!
    @mutex.synchronize { @reject_range_search_when_empty = true }
  end

  def omit_exists!
    @mutex.synchronize { @omit_exists = true }
  end

  def reject_range_search!
    @mutex.synchronize { @reject_range_search = true }
  end

  def reject_all_search!
    @mutex.synchronize { @reject_all_search = true }
  end

  def add_message(raw)
    @mutex.synchronize do
      uid = (@messages.map { |message| message[:uid] }.max || 0) + 1
      @messages << { uid: uid, raw: raw.b }
      uid
    end
  end

  # 受信箱の作り直し(UID の振り直し)。empty: true なら中身も無くなる。
  def recreate_mailbox!(uidvalidity:, empty: false)
    @mutex.synchronize do
      @uidvalidity = uidvalidity
      @messages.clear if empty
      @messages.each_with_index { |message, index| message[:uid] = index + 1 }
    end
  end

  def message_count
    @mutex.synchronize { @messages.size }
  end

  def stop
    @server.close
    @thread.kill
  rescue IOError
    nil
  end

  private

  def accept_loop
    loop do
      socket = @server.accept
      Thread.new(socket) { |client| serve(client) }
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def serve(socket)
    socket.write("* OK FakeImapServer ready\r\n")
    while (line = socket.gets("\r\n"))
      tag, command, *args = line.strip.split(" ")
      # LOGIN の引数(認証情報)は記録しない。
      logged = command.to_s.upcase == "LOGIN" ? "LOGIN" : [command.to_s.upcase, *args].join(" ")
      @mutex.synchronize { @commands << logged }
      case command.to_s.upcase
      when "LOGIN" then socket.write("#{tag} OK LOGIN completed\r\n")
      when "EXAMINE" then examine(socket, tag)
      when "UID" then uid_command(socket, tag, args) || break
      when "LOGOUT"
        socket.write("* BYE logging out\r\n#{tag} OK LOGOUT completed\r\n")
        break
      else socket.write("#{tag} NO not supported by FakeImapServer\r\n")
      end
    end
  rescue IOError, Errno::ECONNRESET, Errno::EPIPE
    nil
  ensure
    socket.close unless socket.closed?
  end

  def examine(socket, tag)
    count, validity, omit_exists = @mutex.synchronize { [@messages.size, @uidvalidity, @omit_exists] }
    exists = omit_exists ? "" : "* #{count} EXISTS\r\n"
    socket.write("#{exists}* OK [UIDVALIDITY #{validity}] UIDs valid\r\n#{tag} OK [READ-ONLY] EXAMINE completed\r\n")
  end

  # 戻り値 false で接続を切る。
  def uid_command(socket, tag, args)
    sub, *rest = args
    case sub.to_s.upcase
    when "SEARCH"
      if reject_range_search?(rest.last)
        socket.write("#{tag} NO Invalid messageset\r\n")
        return true
      end

      uids = search(rest.last)
      socket.write("* SEARCH#{uids.map { |uid| " #{uid}" }.join}\r\n#{tag} OK SEARCH completed\r\n")
    when "FETCH"
      return false if drop_now?

      uid = rest.first.to_i
      index, message = @mutex.synchronize { @messages.each_with_index.map { |m, i| [i, m] }.find { |_i, m| m[:uid] == uid } }
      if message
        socket.write("* #{index + 1} FETCH (UID #{uid} BODY[] {#{message[:raw].bytesize}}\r\n")
        socket.write(message[:raw])
        socket.write(")\r\n")
      end
      socket.write("#{tag} OK FETCH completed\r\n")
    else
      socket.write("#{tag} NO not supported by FakeImapServer\r\n")
    end
    true
  end

  def reject_range_search?(range)
    @mutex.synchronize do
      if range.to_s.include?(":")
        @reject_range_search || (@reject_range_search_when_empty && @messages.empty?)
      else
        @reject_all_search
      end
    end
  end

  # "N:*" は RFC 3501 どおり、N より大きい UID が無くても最大の UID を返す。
  def search(range)
    low = range.to_s.split(":").first.to_i
    uids = @mutex.synchronize { @messages.map { |message| message[:uid] } }
    return [] if uids.empty?

    matched = uids.select { |uid| uid >= low }
    matched.empty? ? [uids.max] : matched
  end

  def drop_now?
    @mutex.synchronize do
      @fetches += 1
      if @drop_after_fetches && @fetches > @drop_after_fetches
        @drop_after_fetches = nil
        true
      else
        false
      end
    end
  end
end
