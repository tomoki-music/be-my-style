require "rails_helper"
require "zip"

RSpec.describe "イベント詳細の演奏リスト（Excel）ダウンロード", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:community) { FactoryBot.create(:community) }
  let(:owner) { FactoryBot.create(:customer, name: "主催者") }
  let(:community_owner) { FactoryBot.create(:customer, name: "コミュニティオーナー") }
  let(:member) { FactoryBot.create(:customer, name: "一般メンバー") }
  let(:vocal_a) { FactoryBot.create(:customer, name: "ボーカルA") }
  let(:vocal_b) { FactoryBot.create(:customer, name: "=1+1") }
  let(:withdrawn) { FactoryBot.create(:customer, name: "退会者") }
  let(:drummer) { FactoryBot.create(:customer, name: "ドラム会員") }
  let(:event) do
    FactoryBot.create(
      :event, :event_with_songs, community: community, customer: owner, event_name: "冬セッション",
      event_start_time: Time.zone.local(2030, 1, 12, 18, 0), event_end_time: Time.zone.local(2030, 1, 12, 21, 0),
      event_entry_deadline: Time.zone.local(2030, 1, 5, 18, 0)
    )
  end

  before do
    community.update!(owner_id: community_owner.id)
    [owner, member, vocal_a, vocal_b, withdrawn, drummer].each do |customer|
      CommunityCustomer.find_or_create_by!(customer: customer, community: community)
    end
  end

  def add_members(join_part, *customers)
    customers.each { |customer| JoinPartCustomer.create!(join_part: join_part, customer: customer) }
  end

  # 共有文字列を展開した1行=1配列の表と、生のシートXMLを返す。
  def read_xlsx(binary)
    Zip::File.open_buffer(StringIO.new(binary)) do |zip|
      shared = Nokogiri::XML(zip.read("xl/sharedStrings.xml")).remove_namespaces!
                       .css("si").map { |si| si.css("t").map(&:text).join }
      sheet_xml = zip.read("xl/worksheets/sheet1.xml")
      rows = Nokogiri::XML(sheet_xml).remove_namespaces!.css("sheetData row").map do |row|
        row.css("c").map do |cell|
          value = cell.at_css("v")&.text
          cell["t"] == "s" && value ? shared[value.to_i] : value.to_s
        end
      end
      return [rows, sheet_xml]
    end
  end

  describe "ダウンロード" do
    let!(:second_song) do
      FactoryBot.create(:song, event: event, song_name: "後の曲", position: 2, youtube_url: "https://youtu.be/reference")
    end
    let!(:first_song) do
      event.songs.first.tap do |song|
        song.update!(song_name: "先の曲", artist_name: "アーティスト", position: 1, performance_start_time: "18:15")
      end
    end
    let!(:band_song) { FactoryBot.create(:song, event: event, song_name: "バンド曲", position: 3) }

    before do
      add_members(FactoryBot.create(:join_part, song: first_song, join_part_name: "Vocal"), vocal_a, vocal_b)
      FactoryBot.create(:join_part, song: first_song, join_part_name: "Guitar")
      add_members(FactoryBot.create(:join_part, song: first_song, join_part_name: "Bass"), withdrawn)
      add_members(FactoryBot.create(:join_part, song: second_song, join_part_name: "Cho"), vocal_a)
      withdrawn.update_column(:is_deleted, true)

      band = event.event_bands.create!(name: "固定バンド", selected_song_ids: [band_song.id])
      band.members.create!(part_name: "Drums", customer: drummer)
      band.members.create!(part_name: "Vocal", display_name: "ゲストボーカル")
    end

    it "作成者は曲順どおり・複数人改行・募集中/対象外・固定メンバー入りの .xlsx を取得できる" do
      sign_in owner
      get performance_list_public_event_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq Events::PerformanceListXlsx::MIME_TYPE
      expect(response.headers["Content-Disposition"]).to include("attachment")

      rows, sheet_xml = read_xlsx(response.body)
      expect(response.headers["Content-Disposition"]).to include(ERB::Util.url_encode("冬セッション_演奏リスト_全曲.xlsx"))
      expect(rows[0].first).to eq "冬セッション【演奏リスト（全曲）】"
      expect(rows[1].first).to include("2030年1月12日(土) 18:00〜21:00")
      expect(rows[5]).to eq ["No.", "演奏時間", "演奏曲目", "Vo", "Gt", "Ba", "Dr", "Key", "Cho", "Other", "演奏動画URL"]

      expect(rows[6]).to eq ["1", "18:15", "先の曲 / アーティスト", "ボーカルA\n=1+1", "募集中", "募集中", "—", "—", "—", "—", ""]
      expect(rows[7]).to eq ["2", "", "後の曲", "—", "—", "—", "—", "—", "ボーカルA", "—", ""]
      expect(rows[8]).to eq ["3", "", "バンド曲\n🎸 バンド出演：固定バンド", "ゲストボーカル", "—", "—", "ドラム会員", "—", "—", "—", ""]

      # 参考動画URLは演奏動画URLに転用せず、表示名以外の会員情報や数式も書き出さない。
      expect(response.body.b).not_to include("youtu.be")
      expect(sheet_xml).not_to include("<f>")
      expect(sheet_xml).to include('state="frozen"', 'orientation="landscape"', 'fitToWidth="1"')
    end

    context "成立曲のみ・曲順おまかせ" do
      let!(:other_band_song) { FactoryBot.create(:song, event: event, song_name: "バンド曲", position: 4) }

      before do
        other_band = event.event_bands.create!(name: "別バンド", selected_song_ids: [other_band_song.id])
        other_band.members.create!(part_name: "Drums", customer: drummer)
      end

      def download(variant)
        get performance_list_public_event_path(event, variant: variant)
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq Events::PerformanceListXlsx::MIME_TYPE
        read_xlsx(response.body).first
      end

      it "全曲版と成立曲版は未成立曲の有無だけが違い、おまかせ版は成立曲版と同じ出演曲・件数になる" do
        sign_in owner
        all_rows = download("all")[6..]
        established_rows = download("established")[6..]
        expect(response.headers["Content-Disposition"]).to include(ERB::Util.url_encode("冬セッション_演奏リスト_成立曲のみ.xlsx"))
        suggested = download("suggested")
        expect(response.headers["Content-Disposition"]).to include(ERB::Util.url_encode("冬セッション_演奏リスト_曲順おまかせ.xlsx"))

        expect(all_rows.map { |row| row[2] }).to eq [
          "先の曲 / アーティスト", "後の曲", "バンド曲\n🎸 バンド出演：固定バンド", "バンド曲\n🎸 バンド出演：別バンド"
        ]
        # 「先の曲」は Guitar が募集中なので未成立。同名のバンド曲も別の出演枠なので2行とも残る。
        expect(established_rows.map { |row| row[2] }).to eq all_rows.drop(1).map { |row| row[2] }
        expect(established_rows.map(&:first)).to eq %w[1 2 3]
        expect(established_rows[1][3..7]).to eq ["ゲストボーカル", "—", "—", "ドラム会員", "—"]
        expect(established_rows[2][6]).to eq "ドラム会員"

        expect(suggested[0].first).to eq "冬セッション【演奏リスト（曲順おまかせ）】"
        expect(suggested[4].first).to include("イベントに登録された曲順・開始時刻は変わりません")
        expect(suggested[5][1]).to eq "元の開始時刻（参考）"
        suggested_rows = suggested[6..]
        expect(suggested_rows.map { |row| row[2] }).to match_array(established_rows.map { |row| row[2] })
        expect(suggested_rows.map(&:first)).to eq %w[1 2 3]
        expect(suggested_rows.map { |row| row[6] }).to include("ドラム会員")
      end

      it "おまかせ版を出力してもイベントの曲順・開始時刻は変わらない" do
        sign_in owner
        expect { download("suggested") }.not_to(change { event.songs.reload.map { |song| [song.id, song.position, song.performance_start_time] } })
      end

      it "期限後にVo・Gt・Ba・Drが揃い空きがKeyだけの曲は、成立曲版に入る" do
        after_deadline_song = FactoryBot.create(:song, event: event, song_name: "期限後成立曲", position: 5)
        %w[Vocal Guitar Bass Drums].each do |part|
          add_members(FactoryBot.create(:join_part, song: after_deadline_song, join_part_name: part), member)
        end
        FactoryBot.create(:join_part, song: after_deadline_song, join_part_name: "Keyboard")
        sign_in owner

        expect(download("established")[6..].map { |row| row[2] }).not_to include("期限後成立曲")
        travel_to(event.event_entry_deadline + 1.minute) do
          expect(download("established")[6..].map { |row| row[2] }).to include("期限後成立曲")
        end
      end

      it "不明な種類はダウンロードできない" do
        sign_in owner
        get performance_list_public_event_path(event, variant: "unknown")
        expect(response).to have_http_status(:not_found)
      end
    end

    context "出演曲未登録のバンド枠" do
      let(:guitarist) { FactoryBot.create(:customer, name: "ギター会員") }
      let!(:band_song_2) { FactoryBot.create(:song, event: event, song_name: "バンド曲2", position: 4) }

      before do
        CommunityCustomer.find_or_create_by!(customer: guitarist, community: community)
        event.event_bands.find_by!(name: "固定バンド").update!(selected_song_ids: [band_song.id, band_song_2.id])

        empty_a = event.event_bands.create!(name: "未登録バンドA")
        empty_a.members.create!(part_name: "Drums", customer: drummer)
        empty_a.members.create!(part_name: "Guitar", customer: guitarist)
        empty_a.members.create!(part_name: "Keyboard", display_name: "ゲスト鍵盤")
        event.event_bands.create!(name: "未登録バンドB").members.create!(part_name: "Vocal", display_name: "ゲスト歌")
      end

      def download(variant)
        get performance_list_public_event_path(event, variant: variant)
        expect(response).to have_http_status(:ok)
        read_xlsx(response.body)
      end

      it "3種類とも表の末尾に1バンド1行で載り、番号・時刻なし・曲の行との二重掲載なし" do
        sign_in owner
        expected_songs = {
          "all" => ["先の曲 / アーティスト", "後の曲", "バンド曲\n🎸 バンド出演：固定バンド", "バンド曲2\n🎸 バンド出演：固定バンド"],
          "established" => ["後の曲", "バンド曲\n🎸 バンド出演：固定バンド", "バンド曲2\n🎸 バンド出演：固定バンド"]
        }

        %w[all established suggested].each do |variant|
          rows, sheet_xml = download(variant)
          body = rows[6..]
          section_index = body.index { |row| row.first == "出演曲未登録のバンド枠" }
          expect(section_index).to eq(body.size - 3), variant

          song_rows = body[0...section_index]
          titles = song_rows.map { |row| row[2] }
          if variant == "suggested"
            expect(titles).to match_array(expected_songs["established"])
            # 固定バンドの2曲はひとまとまりで、バンド内の曲順も変わらない。
            band_index = titles.index("バンド曲\n🎸 バンド出演：固定バンド")
            expect(titles[band_index + 1]).to eq "バンド曲2\n🎸 バンド出演：固定バンド"
          else
            expect(titles).to eq expected_songs[variant]
          end
          expect(song_rows.map(&:first)).to eq((1..song_rows.size).map(&:to_s))
          expect(titles.join).not_to include("未登録バンド")

          expect(body[section_index][1..]).to all(eq(""))
          expect(body[section_index + 1]).to eq ["", "", "🎸 バンド出演：未登録バンドA", "—", "ギター会員", "—", "ドラム会員", "ゲスト鍵盤", "—", "—", ""]
          expect(body[section_index + 2]).to eq ["", "", "🎸 バンド出演：未登録バンドB", "ゲスト歌", "—", "—", "—", "—", "—", "—", ""]
          expect(body.count { |row| row[2].to_s.include?("固定バンド") }).to eq 2
          section_row_number = 6 + section_index + 1
          expect(sheet_xml).to match(/<mergeCell ref=['"]A#{section_row_number}:K#{section_row_number}['"]/)
        end
      end

      it "未登録バンドのドラマーは、おまかせ版の連続数・休憩目安に数えない" do
        # 同じドラマーが叩く11曲。交代に使えるDrなしの曲は「後の曲」1曲だけなので、休憩目安が1回入る。
        11.times do |index|
          song = FactoryBot.create(:song, event: event, song_name: "ドラム曲#{index + 1}", position: 10 + index)
          add_members(FactoryBot.create(:join_part, song: song, join_part_name: "Drums"), drummer)
        end
        [band_song, band_song_2].each(&:destroy!)
        sign_in owner

        body = download("suggested").first[6..]
        song_rows = body.take_while { |row| row.first != "出演曲未登録のバンド枠" }
        expect(song_rows.count { |row| row.first.start_with?("休憩目安") }).to eq 1
        expect(song_rows.count { |row| row[2].to_s.start_with?("ドラム曲") }).to eq 11
        expect(body.last(4).map { |row| row[2] }).to eq [
          "", "🎸 バンド出演：固定バンド", "🎸 バンド出演：未登録バンドA", "🎸 バンド出演：未登録バンドB"
        ]

        # 未登録バンド(固定ドラマー=同じ会員)を消しても、曲の並び・休憩目安の位置は変わらない。
        event.event_bands.destroy_all
        expect(download("suggested").first[6..]).to eq song_rows
      end
    end

    it "出演曲未登録のバンドが無ければ、末尾欄は出さない" do
      sign_in owner
      %w[all established suggested].each do |variant|
        get performance_list_public_event_path(event, variant: variant)
        rows, = read_xlsx(response.body)
        expect(rows.map(&:first)).not_to include("出演曲未登録のバンド枠")
      end
    end

    it "退会者だけのパートは、詳細画面と同じく「募集中」で退会者名を出さない" do
      sign_in owner
      get public_event_path(event)

      doc = Nokogiri::HTML(response.body)
      row = doc.css(".event-songs-table tbody tr").detect { |tr| tr.text.include?("先の曲") }
      bass_cell = row.css("td")[2 + JoinPart::NAME_OPTIONS.index("Bass")]
      expect(bass_cell.text).to include("募集中")
      expect(bass_cell.text).not_to include("退会者")
    end
  end

  describe "権限" do
    let(:admin) { FactoryBot.create(:customer, name: "システム管理者", is_owner: :admin) }
    let(:co_admin) { FactoryBot.create(:customer, name: "管理権限者") }
    let(:other_owner) { FactoryBot.create(:customer, name: "別コミュニティのオーナー") }

    before do
      CommunityOwner.create!(customer: co_admin, community: community)
      FactoryBot.create(:community, owner_id: other_owner.id)
      CommunityCustomer.find_or_create_by!(customer: other_owner, community: community)
    end

    variants = Events::PerformanceListXlsx::VARIANTS

    def expect_allowed(customer)
      sign_in customer
      get public_event_path(event)
      menu = Nokogiri::HTML(response.body).at_css("details.event-download-menu")
      expect(menu).to be_present
      expect(menu["open"]).to be_nil
      expect(menu.at_css("summary").text).to include("演奏リストをダウンロード（Excel）")
      options = menu.css("a.event-download-menu__option").map do |link|
        [link["href"], link.at_css(".event-download-menu__option-title").text, link.at_css(".event-download-menu__option-note").text]
      end
      expect(options).to eq [
        [performance_list_public_event_path(event, variant: "all"), "全曲", "募集中の曲も含む"],
        [performance_list_public_event_path(event, variant: "established"), "成立曲のみ", "成立した曲を登録順に表示"],
        [performance_list_public_event_path(event, variant: "suggested"), "曲順おまかせ", "成立した曲をドラム交代・休憩を考慮して並べる"]
      ]
      expect(Events::PerformanceListXlsx::VARIANTS.keys).to eq %w[all established suggested]
      expect(response.body).not_to include("参加一覧ダウンロード")

      Events::PerformanceListXlsx::VARIANTS.each_key do |variant|
        get performance_list_public_event_path(event, variant: variant)
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq Events::PerformanceListXlsx::MIME_TYPE
      end
      sign_out customer
    end

    def expect_denied(customer)
      sign_in customer
      get public_event_path(event)
      expect(response.body).not_to include("演奏リストをダウンロード")
      expect(Nokogiri::HTML(response.body).css(".event-download-menu")).to be_empty

      [nil, *Events::PerformanceListXlsx::VARIANTS.keys].each do |variant|
        get performance_list_public_event_path(event, variant: variant)
        expect(response).to redirect_to(public_event_path(event))
        expect(response.media_type).not_to eq Events::PerformanceListXlsx::MIME_TYPE
      end
      sign_out customer
    end

    it "作成者・システム管理者・主催コミュニティのオーナー/管理権限者はボタン表示と取得ができる" do
      [owner, admin, community_owner, co_admin].each { |customer| expect_allowed(customer) }
    end

    it "一般メンバーと、別コミュニティのオーナーはボタンが無く、取得も拒否される" do
      [member, other_owner].each { |customer| expect_denied(customer) }
    end

    it "未ログインはログイン画面へ送る" do
      variants.each_key do |variant|
        get performance_list_public_event_path(event, variant: variant)
        expect(response).to have_http_status(:redirect)
        expect(response.location).not_to include("performance_list")
      end
    end

    it "廃止した参加一覧CSVのURLは、作成者を含め誰にも参加者一覧を返さない" do
      song = event.songs.first
      add_members(FactoryBot.create(:join_part, song: song, join_part_name: "Vocal"), member)

      [owner, admin, member].each do |customer|
        sign_in customer
        get public_event_path(event, format: :csv)

        expect(response).to have_http_status(:not_found)
        expect(response.headers["Content-Disposition"]).to be_nil
        expect(response.body).not_to include("曲順", song.song_name, member.name)
        sign_out customer
      end
    end
  end
end
