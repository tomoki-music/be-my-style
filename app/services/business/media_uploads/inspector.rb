module Business
  module MediaUploads
    # 動画・音声ファイルの実際の形式と長さを、ファイルの中身から確かめる。拡張子やブラウザの申告は使わない。
    # ファイル全体は読まない(EC2 に 100MB を持ってこない)。保存先(S3)から必要な範囲だけを読む。
    #   - MP4 / MOV / M4A(ISO BMFF / QuickTime): 先頭のボックスを順にたどり、moov の mvhd から長さ、
    #     各トラックの hdlr から映像(vide)・音声(soun)の有無を読む
    #   - MP3: 先頭の ID3 タグまたは MPEG 音声フレームの同期ビット
    #   - WAV: RIFF / WAVE / fmt チャンク
    # 戻り値: Result(ok?, format, duration, reason)。reason は投稿者に見せる理由(ファイルの中身は含めない)。
    class Inspector
      Result = Struct.new(:ok, :format, :duration, :reason, keyword_init: true) do
        def ok?
          ok
        end
      end

      class InvalidFile < StandardError; end

      HEADER_SIZE = 16
      MAX_TOP_LEVEL_BOXES = 64
      # moov(目次)は通常数十KB〜数MB。これを超えるものは解析しない(壊れたファイル・異常に大きい目次)。
      MAX_MOOV_SIZE = 16.megabytes
      MAX_BOX_DEPTH = 8
      QUICKTIME_BRANDS = ["qt  "].freeze
      AUDIO_BRANDS = ["M4A ", "M4B ", "M4P "].freeze

      def self.call(blob, kind:)
        new(blob, kind).call
      end

      def initialize(blob, kind)
        @blob = blob
        @kind = kind.to_s
        @size = blob.byte_size.to_i
      end

      def call
        return reject("アップロードが完了していません") unless @blob.service.exist?(@blob.key)

        head = read(0, [HEADER_SIZE, @size].min)
        return reject("ファイルが空か、壊れています") if head.bytesize < 12

        if head[4, 4] == "ftyp"
          inspect_iso_media(head)
        elsif @kind == "audio" && wav?(head)
          inspect_wav
        elsif @kind == "audio" && mp3?(head)
          ok("mp3")
        else
          reject(@kind == "video" ? "対応していない動画の形式です（MP4・MOVに対応しています）" : "対応していない音声の形式です（M4A・MP3・WAVに対応しています）")
        end
      rescue InvalidFile, ArgumentError, RangeError
        reject("ファイルが壊れているため、確認できませんでした")
      end

      private

      def read(offset, length)
        raise InvalidFile if offset.negative? || length.negative? || offset + length > @size
        return "".b if length.zero?

        @blob.service.download_chunk(@blob.key, offset...(offset + length)).b
      end

      def ok(format, duration = nil)
        Result.new(ok: true, format: format, duration: duration)
      end

      def reject(reason, format = nil)
        Result.new(ok: false, format: format, reason: reason)
      end

      # ---------- MP4 / MOV / M4A ----------

      def inspect_iso_media(head)
        brand = head[8, 4]
        format = if QUICKTIME_BRANDS.include?(brand) then "mov"
                 elsif AUDIO_BRANDS.include?(brand) then "m4a"
                 else "mp4"
                 end
        moov = find_moov
        return reject("ファイルが壊れているか、撮影・書き出しが完了していません", format) unless moov

        info = parse_moov(moov)
        duration = info[:duration]
        return reject("長さを確認できませんでした", format) if duration.nil? || duration <= 0

        if @kind == "video"
          return reject("映像が含まれていません", format) unless info[:handlers].include?("vide")

          limit = BusinessMediaUpload::VIDEO_MAX_DURATION + BusinessMediaUpload::VIDEO_DURATION_TOLERANCE
          if duration > limit
            return reject("動画が#{BusinessMediaUpload::VIDEO_MAX_DURATION / 60}分を超えています（#{format_duration(duration)}）", format)
          end
        else
          return reject("音声が含まれていません", format) unless info[:handlers].include?("soun")
          return reject("映像を含むファイルは動画として添付してください", format) if info[:handlers].include?("vide")

          format = "m4a"
        end
        ok(format, duration)
      end

      # 先頭から箱(サイズ・種類)を順にたどり、moov の中身を返す。
      def find_moov
        offset = 0
        MAX_TOP_LEVEL_BOXES.times do
          break if offset + 8 > @size

          header = read(offset, [HEADER_SIZE, @size - offset].min)
          size, type, header_size = box_header(header, @size - offset)
          if type == "moov"
            raise InvalidFile if size - header_size > MAX_MOOV_SIZE

            return read(offset + header_size, size - header_size)
          end
          offset += size
        end
        nil
      end

      # [箱全体の大きさ, 種類, 見出しの大きさ]。remaining: 箱が置かれた範囲の残り。
      def box_header(bytes, remaining)
        raise InvalidFile if bytes.bytesize < 8

        size = bytes[0, 4].unpack1("N")
        type = bytes[4, 4]
        header_size = 8
        if size == 1
          raise InvalidFile if bytes.bytesize < 16

          size = bytes[8, 8].unpack1("Q>")
          header_size = 16
        elsif size.zero?
          size = remaining
        end
        raise InvalidFile if size < header_size || size > remaining

        [size, type, header_size]
      end

      def parse_moov(moov)
        info = { duration: nil, handlers: [] }
        each_box(moov, 0) do |type, payload, depth|
          case type
          when "mvhd" then info[:duration] = mvhd_duration(payload)
          when "hdlr" then info[:handlers] << payload[8, 4] if payload.bytesize >= 12
          when "trak", "mdia" then :descend
          end
        end
        info
      end

      # 箱の並びをたどる。ブロックが :descend を返した箱は、その中身もたどる(trak → mdia → hdlr)。
      def each_box(data, depth, &block)
        raise InvalidFile if depth > MAX_BOX_DEPTH

        offset = 0
        while offset + 8 <= data.bytesize
          size, type, header_size = box_header(data[offset, 16], data.bytesize - offset)
          payload = data[offset + header_size, size - header_size]
          each_box(payload, depth + 1, &block) if yield(type, payload, depth) == :descend
          offset += size
        end
      end

      def mvhd_duration(payload)
        raise InvalidFile if payload.bytesize < 20

        if payload.getbyte(0) == 1
          raise InvalidFile if payload.bytesize < 32

          timescale = payload[20, 4].unpack1("N")
          duration = payload[24, 8].unpack1("Q>")
        else
          timescale = payload[12, 4].unpack1("N")
          duration = payload[16, 4].unpack1("N")
        end
        return nil if timescale.zero?

        (duration.to_d / timescale).round(2)
      end

      # ---------- MP3 / WAV ----------

      def wav?(head)
        head[0, 4] == "RIFF" && head[8, 4] == "WAVE"
      end

      def inspect_wav
        chunk = read(12, [64, @size - 12].min)
        chunk.include?("fmt ") ? ok("wav") : reject("ファイルが壊れているため、確認できませんでした", "wav")
      end

      def mp3?(head)
        return true if head[0, 3] == "ID3" && id3_followed_by_frame?(head)

        frame_sync?(head)
      end

      # ID3v2 タグの後ろに MPEG 音声フレームが続くか(タグだけの偽装を弾く)。
      def id3_followed_by_frame?(head)
        tag_size = head[6, 4].bytes.inject(0) { |sum, byte| (sum << 7) | (byte & 0x7f) } + 10
        tag_size += 10 if head.getbyte(5).to_i & 0x10 != 0 # フッター付き
        return false if tag_size + 4 > @size

        frame_sync?(read(tag_size, 4))
      end

      # MPEG 音声フレームの先頭(11ビットの同期・Layer III)。
      def frame_sync?(bytes)
        first = bytes.getbyte(0)
        second = bytes.getbyte(1)
        return false if first.nil? || second.nil?

        first == 0xFF && (second & 0xE0) == 0xE0 && (second & 0x06) == 0x02
      end

      def format_duration(seconds)
        total = seconds.ceil
        format("%<m>d分%<s>02d秒", m: total / 60, s: total % 60)
      end
    end
  end
end
