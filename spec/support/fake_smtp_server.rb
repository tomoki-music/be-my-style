require "socket"

# 手元(127.0.0.1)だけで動く最小限の SMTP サーバー。実際の Net::SMTP の通信(EHLO・MAIL FROM・RCPT TO・DATA・QUIT)を受け、
# 送信側が渡したエンベロープ(MAIL FROM / RCPT TO)と本文を記録する。外部・本番の SMTP には接続しない。
# STARTTLS・AUTH は提示しない(送信側も使わない設定で呼ぶ)。
# - reject_rcpt: true にすると RCPT TO に 550 5.1.1 で応じる(送信時点での拒否の再現)
class FakeSmtpServer
  Transaction = Struct.new(:mail_from, :rcpt_to, :data, keyword_init: true)

  attr_reader :port
  attr_accessor :reject_rcpt

  def initialize
    @transactions = []
    @mutex = Mutex.new
    @reject_rcpt = false
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @thread = Thread.new { accept_loop }
  end

  # 送信側(Mail::SMTP)に渡す設定。暗号化・認証なしで、このサーバーにだけ接続する。
  def smtp_settings
    { address: "127.0.0.1", port: @port, domain: "be-my-style.jp", user_name: nil, password: nil, authentication: nil,
      tls: nil, ssl: nil, enable_starttls: nil, enable_starttls_auto: false, openssl_verify_mode: nil }
  end

  def transactions
    @mutex.synchronize { @transactions.dup }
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
    socket.write("220 fake-smtp.localhost ESMTP\r\n")
    current = nil
    while (line = socket.gets)
      command = line.chomp
      case command
      when /\A(EHLO|HELO)\b/i
        socket.write("250-fake-smtp.localhost\r\n250 8BITMIME\r\n")
      when /\AMAIL FROM:\s*<([^>]*)>/i
        current = Transaction.new(mail_from: Regexp.last_match(1), rcpt_to: [], data: nil)
        socket.write("250 2.1.0 OK\r\n")
      when /\ARCPT TO:\s*<([^>]*)>/i
        if reject_rcpt
          socket.write("550 5.1.1 No such user\r\n")
        else
          current.rcpt_to << Regexp.last_match(1)
          socket.write("250 2.1.5 OK\r\n")
        end
      when /\ADATA\z/i
        socket.write("354 End data with <CR><LF>.<CR><LF>\r\n")
        current.data = read_data(socket)
        @mutex.synchronize { @transactions << current }
        socket.write("250 2.0.0 queued\r\n")
      when /\ARSET\z/i
        current = nil
        socket.write("250 2.0.0 OK\r\n")
      when /\ANOOP\z/i
        socket.write("250 2.0.0 OK\r\n")
      when /\AQUIT\z/i
        socket.write("221 2.0.0 Bye\r\n")
        break
      else
        socket.write("502 5.5.2 Command not implemented\r\n")
      end
    end
  rescue IOError, Errno::ECONNRESET, Errno::EPIPE
    nil
  ensure
    socket.close unless socket.closed?
  end

  def read_data(socket)
    lines = []
    while (line = socket.gets)
      break if line == ".\r\n"

      lines << line.sub(/\A\.\./, ".")
    end
    lines.join
  end
end
