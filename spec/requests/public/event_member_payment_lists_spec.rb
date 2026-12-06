require "rails_helper"
require "zip"

RSpec.describe "イベントのメンバーリスト（集金用）", type: :request do
  let(:community) { FactoryBot.create(:community) }
  let(:creator) { FactoryBot.create(:customer, name: "イベント作成者") }
  let(:community_owner) { FactoryBot.create(:customer, name: "主催オーナー") }
  let(:co_owner) { FactoryBot.create(:customer, name: "共同オーナー") }
  let(:manager) { FactoryBot.create(:customer, name: "マネージャー", is_owner: :manager) }
  let(:admin) { FactoryBot.create(:customer, name: "システム管理者", is_owner: :admin) }
  let(:member) { FactoryBot.create(:customer, name: "一般メンバー") }

  # 両方出演(2曲・2バンド)・セッションのみ・バンドのみ・出演曲未登録バンドのみ・名前入力ゲスト(同名2人+会員と同名)
  let(:both) { FactoryBot.create(:customer, name: "両方さん") }
  let(:session_only) { FactoryBot.create(:customer, name: "=1+1") }
  let(:band_only) { FactoryBot.create(:customer, name: "バンドだけさん") }
  let(:unregistered_band_member) { FactoryBot.create(:customer, name: "曲なしバンドさん") }
  let(:withdrawn) { FactoryBot.create(:customer, name: "退会者") }

  let(:event) { FactoryBot.create(:event, :event_with_songs, community: community, customer: creator, entrance_fee: 1500) }
  let!(:second_song) { FactoryBot.create(:song, event: event, song_name: "2曲目", position: 2) }
  let!(:band_song) { FactoryBot.create(:song, event: event, song_name: "バンド曲", position: 3) }
  let(:band_a) do
    event.event_bands.create!(name: "バンドA", selected_song_ids: [band_song.id]).tap do |band|
      band.members.create!(part_name: "Vocal", customer: both)
      band.members.create!(part_name: "Guitar", customer: band_only)
      band.members.create!(part_name: "Bass", display_name: "山田")
      band.members.create!(part_name: "Drums", customer: withdrawn)
    end
  end
  let(:band_b) do
    # 出演曲が未登録のバンド
    event.event_bands.create!(name: "バンドB").tap do |band|
      band.members.create!(part_name: "Guitar", customer: both)
      band.members.create!(part_name: "Bass", customer: unregistered_band_member)
      band.members.create!(part_name: "Drums", display_name: "山田")
      band.members.create!(part_name: "Keyboard", display_name: "両方さん")
    end
  end

  before do
    community.update!(owner_id: community_owner.id)
    CommunityOwner.create!(community: community, customer: co_owner)
    CommunityEventEditor.create!(community: community, customer: manager)
    [creator, member, manager, both, session_only, band_only, unregistered_band_member, withdrawn].each do |customer|
      CommunityCustomer.find_or_create_by!(customer: customer, community: community)
    end
    band_a
    band_b

    first_song = event.songs.first
    JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: first_song, join_part_name: "Vocal"), customer: session_only)
    JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: first_song, join_part_name: "Guitar"), customer: both)
    JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: second_song, join_part_name: "Cho"), customer: both)
    withdrawn.update_column(:is_deleted, true)
  end

  def roster_rows
    Events::MemberPaymentRoster.call(event.reload)
  end

  def key_for(row_name, band: nil)
    roster_rows.find { |row| row.name == row_name && (band.nil? || row.band_names.first.start_with?(band)) }.key
  end

  # 画面の初期値(セッション=参加費計算、バンド=共通額)を全行に入れた送信内容
  def payload(band_fee: "2000", waive: "1", overrides: {})
    rows = roster_rows.to_h do |row|
      values = {}
      values[:band_fee] = band_fee if row.band?
      values[:session_fee] = row.session_default_fee.to_s if row.session?
      [row.key, values.merge(overrides.fetch(row.key, {}))]
    end
    { waive_session_for_both: waive, band_fee: band_fee, rows: rows }
  end

  def read_xlsx(binary)
    Zip::File.open_buffer(StringIO.new(binary)) do |zip|
      shared = Nokogiri::XML(zip.read("xl/sharedStrings.xml")).remove_namespaces!
                       .css("si").map { |si| si.css("t").map(&:text).join }
      sheet = Nokogiri::XML(zip.read("xl/worksheets/sheet1.xml")).remove_namespaces!
      return sheet.css("sheetData row").map do |row|
        row.css("c").map do |cell|
          value = cell.at_css("v")&.text
          formula = cell.at_css("f")&.text
          text = cell["t"] == "s" && value ? shared[value.to_i] : value
          { ref: cell["r"], value: text, formula: formula, type: cell["t"] }
        end
      end
    end
  end

  describe "権限" do
    it "主催オーナー・CommunityOwner・システム管理者は画面を開けて、詳細に入口が出る" do
      [community_owner, co_owner, admin].each do |customer|
        sign_in customer
        get public_event_member_payment_list_path(event)
        expect(response).to have_http_status(:ok), "#{customer.name} が開けない"
        get public_event_path(event)
        link = Nokogiri::HTML(response.body).at_css(".member-payment-list-link")
        expect(link&.[]("href")).to eq public_event_member_payment_list_path(event)
        # 演奏リストの開閉メニューの中ではなく、独立したボタンとして出す。
        expect(link.ancestors("details")).to be_empty
        sign_out customer
      end
    end

    it "イベント作成者・マネージャー・一般メンバーは入口が出ず、画面も出力も拒否される" do
      [creator, manager, member].each do |customer|
        sign_in customer
        get public_event_path(event)
        expect(Nokogiri::HTML(response.body).css(".member-payment-list-link")).to be_empty, "#{customer.name} に入口が出ている"

        get public_event_member_payment_list_path(event)
        expect(response).to redirect_to(public_event_path(event))

        post public_event_member_payment_list_path(event), params: payload
        expect(response).to redirect_to(public_event_path(event))
        expect(response.media_type).not_to eq Events::XlsxFormatting::MIME_TYPE
        sign_out customer
      end
    end

    it "未ログインはログイン画面へ" do
      get public_event_member_payment_list_path(event)
      expect(response).to redirect_to(new_customer_session_path)
    end
  end

  describe "名簿" do
    it "会員IDで1人1行にまとめ、ゲストは名前で統合せず、退会者は載せない" do
      rows = roster_rows
      expect(rows.map { |row| [row.name, row.kind, row.band_names, row.session_default_fee] }).to eq [
        ["=1+1", :session, [], 1500],
        ["両方さん", :both, %w[バンドA バンドB], 1500],
        ["バンドだけさん", :band, ["バンドA"], nil],
        ["曲なしバンドさん", :band, ["バンドB"], nil],
        ["山田", :band, ["バンドA（Bass）"], nil],
        ["山田", :band, ["バンドB（Drums）"], nil],
        ["両方さん", :band, ["バンドB（Keyboard）"], nil]
      ]
      expect(rows.map(&:key).uniq.size).to eq rows.size
    end

    it "セッション参加費の初期値は集金チェック票と同じ計算(会員特典の適用額を差し引く)" do
      JoinPartCustomer.where(customer: session_only).update_all(session_credit_applied: true, session_credit_amount: 1000)
      row = roster_rows.find { |r| r.name == "=1+1" }
      expect(row.session_default_fee).to eq event.participant_remaining_fee_for(session_only)
      expect(row.session_default_fee).to eq 500
    end

    it "画面に初期値(セッション=参加費計算・バンド=未入力)と初期ONのチェックが出る" do
      sign_in community_owner
      get public_event_member_payment_list_path(event)
      html = Nokogiri::HTML(response.body)
      expect(html.at_css("#waive_session_for_both")["checked"]).to be_present
      both_key = key_for("両方さん", band: "バンドA")
      expect(html.at_css("#session-fee-#{both_key}")["value"]).to eq "1500"
      expect(html.at_css("#band-fee-#{both_key}")["value"]).to be_blank
      expect(html.css(".member-payment-list__row").size).to eq 7
    end
  end

  describe "Excel出力" do
    before { sign_in community_owner }

    it "チェックONなら両方出演はバンド分だけ。数値セル・SUM式・集金チェック空欄で、合計が一致する" do
      both_key = key_for("両方さん", band: "バンドA")
      post public_event_member_payment_list_path(event),
           params: payload(overrides: { both_key => { band_fee: "2500", session_fee: "1200" } })

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq Events::XlsxFormatting::MIME_TYPE
      expect(response.headers["Content-Disposition"]).to include("attachment")

      rows = read_xlsx(response.body)
      expect(rows[3].map { |c| c[:value] }).to eq %w[名前 参加区分 バンド名 バンド請求額 セッション請求額 合計請求額 集金チェック]
      body = rows[4..-2]
      expect(body.map { |r| r[0][:value] }).to eq ["=1+1", "両方さん", "バンドだけさん", "曲なしバンドさん", "山田", "山田", "両方さん"]
      expect(body.map { |r| r[1][:value] }).to eq %w[セッション 両方 バンド バンド バンド バンド バンド]
      expect(body[1][2][:value]).to eq "バンドA\nバンドB"

      # 名前は式として扱わない(文字列セル)
      expect(body[0][0][:formula]).to be_nil
      expect(body[0][0][:type]).to eq "s"

      amounts = body.map { |r| [r[3][:value], r[4][:value], r[5][:value]] }
      expect(amounts).to eq [
        [nil, "1500", "1500"], ["2500", "0", "2500"], ["2000", nil, "2000"], ["2000", nil, "2000"],
        ["2000", nil, "2000"], ["2000", nil, "2000"], ["2000", nil, "2000"]
      ]
      # 金額は数値セル(文字列ではない)、合計はSUM式
      expect(body[1][3][:type]).to be_nil.or eq("n")
      expect(body[1][5][:formula]).to eq "SUM(D6:E6)"
      # 集金チェック欄は空欄
      expect(body.map { |r| r[6][:value] }.compact).to be_empty

      total = rows.last
      expect(total[0][:value]).to eq "集金予定合計"
      expect(total[5][:formula]).to eq "SUM(F5:F11)"
      expect(total[5][:value]).to eq "14000"
      expect(body.sum { |r| r[3][:value].to_i + r[4][:value].to_i }).to eq 14_000
    end

    it "チェックOFFなら両方出演の人は入力したセッション額で請求する(セッションのみの人は変わらない)" do
      both_key = key_for("両方さん", band: "バンドA")
      post public_event_member_payment_list_path(event),
           params: payload(waive: "0", overrides: { both_key => { session_fee: "1200" } })

      rows = read_xlsx(response.body)
      body = rows[4..-2]
      expect(body[0].values_at(4, 5).map { |c| c[:value] }).to eq %w[1500 1500]
      expect(body[1].values_at(3, 4, 5).map { |c| c[:value] }).to eq %w[2000 1200 3200]
      expect(rows.last[5][:value]).to eq "14700"
    end

    it "バンドもセッションも明示的な0円は無料として出力できる" do
      post public_event_member_payment_list_path(event), params: payload(band_fee: "0", waive: "0")
      expect(response.media_type).to eq Events::XlsxFormatting::MIME_TYPE
      expect(read_xlsx(response.body).last[5][:value]).to eq "3000"
    end

    it "イベントの参加費設定や集金チェック票の記録は変えない" do
      expect do
        post public_event_member_payment_list_path(event), params: payload(band_fee: "3000")
      end.not_to(change { [event.reload.entrance_fee, EventPaymentCheck.count, JoinPartCustomer.pluck(:session_credit_amount)] })
    end

    shared_examples "出力せず画面に戻る" do |message|
      it do
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.media_type).to eq "text/html"
        expect(response.body).to include(message)
      end
    end

    context "バンド参加費が未入力の人がいる" do
      before { post public_event_member_payment_list_path(event), params: payload(band_fee: "") }

      include_examples "出力せず画面に戻る", "バンドだけさんさんのバンド参加費が未入力です"
    end

    context "負の金額" do
      before do
        post public_event_member_payment_list_path(event),
             params: payload(overrides: { key_for("=1+1") => { session_fee: "-500" } })
      end

      include_examples "出力せず画面に戻る", "=1+1さんのセッション参加費は 0〜1,000,000 の整数"
    end

    context "小数・文字・上限超え" do
      %w[1.5 abc 1000001].each do |value|
        it "#{value} はエラー" do
          post public_event_member_payment_list_path(event),
               params: payload(overrides: { key_for("バンドだけさん") => { band_fee: value } })
          expect(response).to have_http_status(:unprocessable_entity)
          expect(response.body).to include("バンドだけさんさんのバンド参加費は 0〜1,000,000 の整数")
        end
      end
    end

    it "チェックONの両方出演者は、隠れたセッション欄が不正でも0円として扱う" do
      both_key = key_for("両方さん", band: "バンドA")
      post public_event_member_payment_list_path(event), params: payload(overrides: { both_key => { session_fee: "" } })
      expect(response.media_type).to eq Events::XlsxFormatting::MIME_TYPE
    end

    context "このイベントの参加者ではない行が混じっている" do
      before do
        params = payload
        params[:rows]["c#{member.id}"] = { session_fee: "0" }
        post public_event_member_payment_list_path(event), params: params
      end

      include_examples "出力せず画面に戻る", "参加メンバーが変わったため出力できませんでした"
    end

    context "画面を開いた後に参加者が増えた" do
      before do
        params = payload
        JoinPartCustomer.create!(join_part: FactoryBot.create(:join_part, song: second_song, join_part_name: "Bass"), customer: member)
        post public_event_member_payment_list_path(event), params: params
      end

      include_examples "出力せず画面に戻る", "参加メンバーが変わったため出力できませんでした"
    end

    it "エラーで戻ったときは入力値とチェック状態を保つ" do
      both_key = key_for("両方さん", band: "バンドA")
      post public_event_member_payment_list_path(event),
           params: payload(band_fee: "", waive: "0", overrides: { both_key => { band_fee: "2500", session_fee: "1200" } })
      html = Nokogiri::HTML(response.body)
      expect(html.at_css("#waive_session_for_both")["checked"]).to be_nil
      expect(html.at_css("#band-fee-#{both_key}")["value"]).to eq "2500"
      expect(html.at_css("#session-fee-#{both_key}")["value"]).to eq "1200"
    end
  end
end
