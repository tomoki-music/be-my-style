module Public::EventsHelper
  # イベント詳細「演奏リストをダウンロード（Excel）」の選択肢。全曲・成立曲のみは Events::PerformanceListXlsx::VARIANTS、
  # タイムスケジュール作成は時間設定の画面(そこからプレビュー・Excel)へ進む。
  PERFORMANCE_LIST_DOWNLOAD_OPTIONS = [
    { variant: "all", label: "全曲", note: "募集中の曲も含む" },
    { variant: "established", label: "成立曲のみ", note: "成立した曲を登録順に表示" },
    { time_schedule: true, label: "タイムスケジュール作成", note: "時間を設定して進行表をプレビュー・Excel出力" }
  ].freeze

  def performance_list_download_options(event)
    PERFORMANCE_LIST_DOWNLOAD_OPTIONS.map do |option|
      url = option[:time_schedule] ? public_event_time_schedule_path(event) : performance_list_public_event_path(event, variant: option[:variant])
      option.merge(url: url)
    end
  end

  # 「リクエストした人」の選択肢。候補(今の開催コミュニティのメンバー)に、登録済みの人と入力中の人も加える。
  # 候補から外れた人が選択肢に無いと、そのまま保存しただけで記録が消えてしまうため。
  def requested_by_customer_options(song, candidates)
    options = candidates.map { |customer| [customer.name, customer.id] }
    stored_id = song.requested_by_customer_id_in_database
    extra_ids = [stored_id, song.requested_by_customer_id].compact.uniq - candidates.map(&:id)
    return options if extra_ids.empty?

    extras = Customer.where(id: extra_ids).map do |customer|
      [customer.id == stored_id ? "#{customer.name}（現在の設定）" : customer.name, customer.id]
    end
    extras + options
  end

  # 削除を止めたイベントごとの、閲覧者が実際に開けるリンク。
  def community_destroy_blocked_event_links(event)
    links = []
    links << ["管理画面で主催を変更", edit_admin_event_path(event)] if admin_signed_in?
    if current_customer&.admin? || current_customer&.music_user?
      links << ["イベント詳細", public_event_path(event)]
      links << ["イベントを編集", edit_public_event_path(event)] if current_customer.can_edit_event?(event)
    end
    links
  end

  # カード描画に必要な値だけをViewへ渡す。YouTube URLが無い/解析できない場合はnilを返し、
  # 呼び出し側(View)はカードを描画しないだけで済む(fallbackロジックをHamlに書かせない)。
  YoutubeCardData = Struct.new(:thumbnail_url, :video_url, :title, :author_name, keyword_init: true)

  # @experienced_customers_by_song_part(PerformanceHistory::ExperiencedCustomersQuery#call
  # の戻り値)から、表示中の曲・パートに対応する経験者一覧を取り出す。
  #
  # キー生成をQuery::key_forに一元化することで、Hamlが生のjoin_part_nameのまま
  # (パート名の表記ゆれを正規化せずに)キーを組み立てて参照キーがずれる事故を防ぐ
  # (例: 過去イベント側が旧表記"ボーカル"で登録されており、現在イベント側も同じ
  # "ボーカル"のままの場合、正規化しないと一致しない)。
  #
  # 戻り値は常にArray。ExperiencedCustomersQuery#callは経験者が1人でもいると
  # デフォルト値の無い素のHashを返すため、経験者のいない曲・パートのキーでは
  # nilが返り得る。呼び出し側(experienced_customers_for_display等)がArray前提で
  # 扱えるよう、ここで空配列に正規化する。
  def experienced_customers_for(song, raw_part_name)
    key = PerformanceHistory::ExperiencedCustomersQuery.key_for(song.song_master_id, raw_part_name)
    return [] if key.nil?

    (@experienced_customers_by_song_part || {})[key] || []
  end

  # 表示中の曲・パート・経験者に対する直近のエントリー依頼メール送信レコードを返す(無ければ nil)。
  # コントローラで1クエリ取得済みの @entry_invitations_by_key(キー: [song_id, join_part_id, customer_id])
  # のみを参照し、曲数×パート数×経験者数分の追加クエリを発生させない。
  def entry_invitation_for(song, join_part, customer)
    (@entry_invitations_by_key || {})[[song.id, join_part.id, customer.id]]
  end

  # 固定パート列(JoinPart::NAME_OPTIONS)ごとに、その列へ表示すべきJoinPartを返す。
  #
  # 2025年1月のセレクトボックス化以前の自由入力("ボーカル"等)も、PartNameNormalizerで
  # 正規化した結果が列名と一致すれば同じ固定列へ寄せる。生の完全一致
  # (jp.join_part_name == part_name)だと旧表記が「該当パートなし(ー)」に落ちてしまう。
  # 意味を一意に決められない旧表記(normalizeがnilを返す値)は、従来どおりどの固定列にも出さない。
  #
  # 旧表記と新表記が同じ曲に併存し、同じ正規化パートになるケースがあり得るため配列で返し、
  # 呼び出し側が各JoinPartを個別に描画する(1件だけ黙って捨てない)。
  # song.join_partsはコントローラでpreload済みのため追加SQLは発生しない。
  def normalized_join_parts_for_column(song, column_name)
    song.join_parts.select do |join_part|
      PerformanceHistory::PartNameNormalizer.normalize(join_part.join_part_name) == column_name
    end
  end

  SONG_PART_SUMMARY_LABELS = {
    "Vocal" => "Vo", "Guitar" => "Gt", "Bass" => "Ba", "Drums" => "Dr", "Keyboard" => "Key", "Other" => "Other"
  }.freeze
  SONG_PART_SUMMARY_ALWAYS = %w[Vocal Guitar Bass Drums Keyboard].freeze

  # entry_join_part_id: 一覧から直接申し込むときに選ぶ枠。空き枠を優先し、空きが無ければ担当者のいる枠に
  # 追加で入る(通常のセッションパートは定員が無く、参加フォーム・サーバー側も担当者の有無で受付を止めない)。
  # 閲覧者がその列のすべての枠に参加済みのときだけ nil。
  SongPartSummary = Struct.new(:label, :state, :status_text, :open_count, :entry_join_part_id, keyword_init: true)

  # スマホの1曲1行表示で使う、パートごとの状況。判定はPC表と同じく
  # normalized_join_parts_for_column と Song#recruiting_join_parts だけを使う。
  # Vo/Gt/Ba/Dr/Key は常に出し、Other と固定列に寄せられない旧表記パートは該当曲だけに出す。
  # 一般募集のないバンド出演曲は対象外(呼び出し側で固定メンバー表示にする)。
  def song_part_summaries(song, recruiting_parts = song.recruiting_join_parts, viewer: nil)
    recruiting_ids = recruiting_parts.map(&:id).to_set
    summaries = JoinPart::NAME_OPTIONS.filter_map do |column_name|
      join_parts = normalized_join_parts_for_column(song, column_name)
      next if join_parts.empty? && !SONG_PART_SUMMARY_ALWAYS.include?(column_name)

      build_song_part_summary(SONG_PART_SUMMARY_LABELS.fetch(column_name), join_parts, recruiting_ids, viewer)
    end
    unmapped = song.join_parts.select { |join_part| PerformanceHistory::PartNameNormalizer.normalize(join_part.join_part_name).nil? }
    unmapped.group_by(&:join_part_name).each do |name, join_parts|
      summaries << build_song_part_summary(name, join_parts, recruiting_ids, viewer)
    end
    summaries
  end

  def build_song_part_summary(label, join_parts, recruiting_ids, viewer = nil)
    return SongPartSummary.new(label: label, state: :none, status_text: "対象外", open_count: 0) if join_parts.empty?

    open_parts = join_parts.select { |join_part| recruiting_ids.include?(join_part.id) }
    open_count = open_parts.size
    # preload済みの customers だけを見る(追加SQLなし)。
    enterable = join_parts.reject { |join_part| viewer && join_part.customers.any? { |customer| customer.id == viewer.id } }
    entry_part = (open_parts & enterable).first || enterable.first
    attrs = { label: label, open_count: open_count, entry_join_part_id: entry_part&.id }
    if open_count == join_parts.size
      SongPartSummary.new(state: :open, status_text: "募集中", **attrs)
    elsif open_count.positive?
      SongPartSummary.new(state: :partial, status_text: "担当あり", **attrs)
    else
      member_count = join_parts.sum { |join_part| join_part.customers.reject(&:is_deleted).size }
      SongPartSummary.new(state: :filled, status_text: "#{member_count}人参加", **attrs)
    end
  end

  # セル内「演奏経験のある人」表示用の集合。基礎集合(ExperiencedCustomersQuery)から、
  # そのセルの現在の参加者をCustomer IDで差し引く(同じセルで参加者表示と経験者表示を
  # 二重に出さない)。exclude_customer_idsは呼び出し側がpreload済みの
  # join_part.customersから組み立てるため、追加SQLは発生しない。
  def experienced_customers_for_display(song, raw_part_name, exclude_customer_ids: [])
    customers = experienced_customers_for(song, raw_part_name)
    return customers if exclude_customer_ids.blank?

    excluded = exclude_customer_ids.to_set
    customers.reject { |customer| excluded.include?(customer.id) }
  end

  # 主催者向けエントリー依頼候補の「表示状態」。checkboxの有効・無効とバッジ文言だけを決める。
  # 送信可否の最終判断はサーバー側(TargetResolver / BatchSender / Sender)が独立して再計算する。
  #
  # 参照するのは @entry_invitations_by_key(コントローラで1クエリ取得済み)と、
  # preload済みのjoin_part.customers / song.join_parts のみ。候補ごとの追加SQLは発生させない。
  #
  # パートの募集状態(recruiting_join_parts)は候補可否に使わない。過去に同じ曲・同じパートを
  # 演奏した経験者であれば、対象パートが現在「募集終了」でも依頼できる(通常のエントリー導線に
  # 募集中判定が無く、募集終了パートへも参加できるため、依頼可否と実エントリー可否を揃える)。
  #
  # 優先順位:
  #   1. already_entered(データ不整合時の防御。通常は現在参加者を集合から除外済み)
  #   2. event_ended
  #   3. recently_invited
  #   4. invited_resendable
  #   5. invitable
  EntryInvitationCandidateState = Struct.new(:key, :checkbox_enabled, :badge, keyword_init: true)

  def entry_invitation_candidate_state(song, join_part, customer, current_member_ids: [])
    if current_member_ids.include?(customer.id)
      return EntryInvitationCandidateState.new(key: :already_entered, checkbox_enabled: false, badge: "エントリー済み")
    end

    if @event&.ended?
      return EntryInvitationCandidateState.new(key: :event_ended, checkbox_enabled: false, badge: "開催終了")
    end

    invitation = entry_invitation_for(song, join_part, customer)
    if invitation&.within_resend_window?
      return EntryInvitationCandidateState.new(key: :recently_invited, checkbox_enabled: false, badge: "依頼済み")
    end

    if invitation.present?
      return EntryInvitationCandidateState.new(key: :invited_resendable, checkbox_enabled: true, badge: "再依頼可")
    end

    EntryInvitationCandidateState.new(key: :invitable, checkbox_enabled: true, badge: nil)
  end

  # 楽曲表内に「いま選択できる(チェックボックスが有効な)エントリー依頼候補」が1人でもいるか。
  # Viewの列描画(normalized_join_parts_for_column)と同じ経路でたどり、実際にチェックボックスが
  # 描画されるセルだけを対象に entry_invitation_candidate_state.checkbox_enabled を数える。
  #
  # 参照するのは @experienced_customers_by_song_part / @entry_invitations_by_key と
  # preload済みの song.join_parts・join_part.customers のみで、候補ごとの追加SQLは発生させない。
  # このフラグは送信ボタンのdisabled表示(UX補助)に使うだけで、送信可否の最終判断は
  # サーバー側(TargetResolver / BatchSender / Sender)が独立して再検証する。
  def entry_invitation_has_selectable_candidate?
    return @entry_invitation_has_selectable_candidate if defined?(@entry_invitation_has_selectable_candidate)

    @entry_invitation_has_selectable_candidate =
      @event.songs.any? do |song|
        # バンド出演曲はエントリー依頼の対象外(楽曲表にも候補を描画しない)。
        next false if song.band_performance?

        JoinPart::NAME_OPTIONS.any? do |column_name|
          normalized_join_parts_for_column(song, column_name).any? do |join_part|
            member_ids = join_part.customers.map(&:id)
            candidates = experienced_customers_for_display(
              song, join_part.join_part_name, exclude_customer_ids: member_ids
            )
            Array(candidates).any? do |customer|
              entry_invitation_candidate_state(
                song, join_part, customer, current_member_ids: member_ids
              ).checkbox_enabled
            end
          end
        end
      end
  end

  def youtube_card_for(song)
    return nil if song.youtube_url.blank?

    resolved = Youtube::UrlResolver.call(song.youtube_url)
    return nil if resolved.nil?

    YoutubeCardData.new(
      thumbnail_url: resolved.thumbnail_url,
      video_url: resolved.canonical_url,
      title: song.song_name.presence || "YouTubeで動画を見る",
      author_name: song.artist_name.presence
    )
  end
end
