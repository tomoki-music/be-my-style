module Business
  module ProjectThreads
    # 既存スレッドの設定(タイトル・説明・一覧の見た目・イメージ画像と表示位置)を引き継いで、同じプロジェクトに
    # 新しいスレッドを作る。会話・既読・固定・案内・作成者などの履歴は引き継がない。
    #
    # イメージ画像は blob を共有せず、保存するときに元画像の中身を複製した別の blob を付ける。
    # 共有すると、片方の画像の差し替え・削除やスレッドの削除で purge されたとき、もう片方の画像まで消えるため。
    # フォーム表示の時点では何もアップロードしないので、キャンセルしても画像データは残らない。
    class Copy
      TITLE_SUFFIX = "（コピー）".freeze

      # 新規作成フォームの初期値。保存はしない。
      def self.build(source)
        source.project.project_threads.build(
          title: copy_title(source.title),
          description: source.description,
          list_color: source.list_color,
          list_icon: source.list_icon,
          list_background_image_position_x: source.list_background_image_position_x,
          list_background_image_position_y: source.list_background_image_position_y
        )
      end

      # 「（コピー）」を付けても文字数上限に収まるよう、元のタイトルを切り詰める。
      def self.copy_title(title)
        "#{title.to_s.first(ProjectThread::TITLE_MAX_LENGTH - TITLE_SUFFIX.length)}#{TITLE_SUFFIX}"
      end

      # thread: フォームの値を入れた未保存のスレッド(作成者は呼び出し側で設定済み)。
      # copy_image: コピー元のイメージ画像を引き継ぐか。新しい画像を選んだときはそちらを優先する。
      def self.save(thread:, source:, copy_image:)
        new(thread, source, copy_image).save
      end

      def initialize(thread, source, copy_image)
        @thread = thread
        @source = source
        @copy_image = copy_image
      end

      def save
        return @thread.save if new_image_selected?
        return save_without_image unless @copy_image && @source.list_background_image.attached?
        # 入力に誤りがあるときは、画像をダウンロードせずにフォームへ戻す。
        return false unless @thread.valid?

        save_with_copied_image
      end

      private

      def new_image_selected?
        @thread.attachment_changes.key?("list_background_image")
      end

      def save_without_image
        @thread.list_background_image_position_x = nil
        @thread.list_background_image_position_y = nil
        @thread.save
      end

      # 添付のアップロードは save の after_commit で行われるため、一時ファイルを開いている間に保存まで終える。
      def save_with_copied_image
        blob = @source.list_background_image.blob
        blob.open do |file|
          @thread.list_background_image.attach(io: file, filename: blob.filename.to_s, content_type: blob.content_type)
          @thread.save
        end
      rescue ActiveStorage::FileNotFoundError
        # 元画像のファイルが保存先に無い(壊れている)ときは、画像なしで作る(ダウンロードの段階で失敗するため未添付のまま)。
        Rails.logger.warn("[Business::ProjectThreads::Copy] source image missing thread_id=#{@source.id} blob_id=#{blob&.id}")
        save_without_image
      end
    end
  end
end
