module Business
  module MediaUploads
    # 動画・音声のアップロードを始めてよいか(署名付き URL を発行する前の確認)。
    # 形式(拡張子)・容量・1人あたりの未使用の件数・24時間の件数と容量を確かめる。呼び出し側で会員の行ロックの中で呼ぶ。
    # 戻り値: Result(ok?, kind, content_type, message)。content_type は拡張子から決めた正規の形式(S3 に保存する Content-Type)。
    module Admission
      Result = Struct.new(:ok, :kind, :content_type, :message, keyword_init: true) do
        def ok?
          ok
        end
      end

      module_function

      def call(customer:, filename:, byte_size:)
        format = BusinessMediaUpload.format_for(filename)
        unless format
          return deny("「#{filename}」は添付できない形式です。添付できるのは#{BusinessMediaUpload.allowed_types_description}です。")
        end

        size = byte_size.to_i
        kind = format[:kind]
        max = BusinessMediaUpload.max_size_for(kind)
        return deny("「#{filename}」は空のファイルです。") unless size.positive?
        if size > max
          return deny(size_error_message(kind, filename))
        end

        uploads = BusinessMediaUpload.where(customer_id: customer.id)
        if uploads.unattached.count >= BusinessMediaUpload::PENDING_MAX_COUNT
          return deny("送信していない動画・音声が多いため、アップロードできません。送信するか、取り消してからお試しください。")
        end

        recent = uploads.recent
        if recent.count >= BusinessMediaUpload::DAILY_MAX_COUNT ||
           recent.sum(:byte_size) + size > BusinessMediaUpload::DAILY_MAX_BYTES
          return deny("動画・音声のアップロードが24時間の上限に達しました。時間をおいてお試しください。")
        end

        Result.new(ok: true, kind: kind, content_type: format[:canonical])
      end

      # 動画は長さと容量の両方の条件を出し、収める方法も添える(長さは足りていても、画質のままでは容量を超えやすい)。
      def size_error_message(kind, filename)
        if kind == :video
          "#{BusinessMediaUpload.video_limit_sentence}。「#{filename}」は#{BusinessMediaUpload::VIDEO_MAX_SIZE / 1.megabyte}MBを超えています。" \
            "短く切るか、画質を下げて書き出してから選んでください。"
        else
          "音声は1ファイル#{BusinessMediaUpload::AUDIO_MAX_SIZE / 1.megabyte}MBまでです（「#{filename}」は超えています）。"
        end
      end

      def deny(message)
        Result.new(ok: false, message: message)
      end
    end
  end
end
