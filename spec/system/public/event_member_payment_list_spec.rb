require "rails_helper"
require "zip"

# メンバーリスト(集金用)の確認画面。チェック(両方出演はセッション無料)の切り替え・共通額の反映・個別編集で
# 行の請求額と集金予定合計が更新され、その画面の内容で出力したExcelの合計が画面と一致すること。
#
# 他の system spec と同じ理由(このheadless Chrome環境では実クリックがDOMへ反映されないことがある)で、
# 入力・クリックは page.execute_script で行う。
RSpec.describe "メンバーリスト（集金用）の確認画面", type: :system do
  before { driven_by :selenium_chrome_headless }

  let(:community) { create(:community) }
  let(:owner) { create(:customer, name: "主催オーナー") }
  let(:both) { create(:customer, name: "両方さん") }
  let(:session_only) { create(:customer, name: "セッションだけさん") }
  let(:band_only) { create(:customer, name: "バンドだけさん") }
  let(:event) { create(:event, :event_with_songs, community: community, customer: owner, entrance_fee: 1500) }

  before do
    community.update!(owner_id: owner.id)
    [owner, both, session_only, band_only].each { |c| CommunityCustomer.find_or_create_by!(customer: c, community: community) }
    song = event.songs.first
    create(:join_part_customer, join_part: create(:join_part, song: song, join_part_name: "Vocal"), customer: session_only)
    create(:join_part_customer, join_part: create(:join_part, song: song, join_part_name: "Guitar"), customer: both)
    # 出演曲が未登録のバンド(固定メンバーだけ)
    band = event.event_bands.create!(name: "曲なしバンド")
    band.members.create!(part_name: "Vocal", customer: both)
    band.members.create!(part_name: "Guitar", customer: band_only)
    band.members.create!(part_name: "Bass", display_name: "ゲスト山田")
  end

  def sign_in_via_form(target)
    visit new_customer_session_path
    fill_in "customer_email", with: target.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  def set_value(selector, value)
    page.execute_script(<<~JS, selector, value)
      var input = document.querySelector(arguments[0]);
      input.value = arguments[1];
      input.dispatchEvent(new Event('input', { bubbles: true }));
    JS
  end

  def click_js(selector)
    page.execute_script("document.querySelector(arguments[0]).click()", selector)
  end

  def row_total(customer)
    find("#member-payment-c#{customer.id} .member-payment-list__row-total-value").text
  end

  def grand_total
    find(".member-payment-list__grand-total-value").text
  end

  # 画面のフォームをそのまま送信し、返ってきた .xlsx を Ruby 側で読み戻す(ブラウザのダウンロード保存を介さない)。
  def submit_form_and_fetch_xlsx
    base64 = page.evaluate_async_script(<<~JS)
      var done = arguments[arguments.length - 1];
      var form = document.getElementById('member-payment-list-form');
      fetch(form.action, { method: 'POST', body: new FormData(form), credentials: 'same-origin' })
        .then(function (response) { return response.arrayBuffer(); })
        .then(function (buffer) {
          var bytes = new Uint8Array(buffer);
          var binary = '';
          for (var i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
          done(btoa(binary));
        });
    JS
    Base64.decode64(base64)
  end

  def xlsx_amounts(binary)
    Zip::File.open_buffer(StringIO.new(binary)) do |zip|
      sheet = Nokogiri::XML(zip.read("xl/worksheets/sheet1.xml")).remove_namespaces!
      rows = sheet.css("sheetData row").map { |row| row.css("c").map { |cell| cell.at_css("v")&.text } }
      return { body: rows[4..-2].map { |r| [r[3].to_i, r[4].to_i, r[5].to_i] }, total: rows.last[5].to_i }
    end
  end

  it "初期ONで両方出演はバンド分だけ、OFFで編集済みのセッション額に戻り、Excelの合計が画面と一致する" do
    sign_in_via_form(owner)
    visit public_event_member_payment_list_path(event)

    expect(page).to have_css("#waive_session_for_both:checked")
    # 両方出演の会員はセッション参加者の名前で1行、ゲストは別行
    expect(all(".member-payment-list__name").map(&:text)).to eq %w[セッションだけさん 両方さん バンドだけさん ゲスト山田]
    expect(page).to have_css("#member-payment-c#{both.id}.member-payment-list__row--waived")
    expect(row_total(session_only)).to eq "1,500円"
    expect(row_total(both)).to eq "未入力あり"
    expect(page).to have_content("金額が未入力・不正な人が3人います")

    # 共通額を入力すると全バンド出演者に反映
    set_value("#band_fee", "2000")
    expect(row_total(both)).to eq "2,000円"
    expect(row_total(band_only)).to eq "2,000円"
    expect(grand_total).to eq "7,500円" # 1500 + 2000*3

    # 両方出演の人のセッション額を個別に編集してからOFF → 編集済みの額が戻る
    click_js("#waive_session_for_both")
    set_value("#session-fee-c#{both.id}", "800")
    click_js("#waive_session_for_both")
    expect(page).to have_css("#member-payment-c#{both.id}.member-payment-list__row--waived")
    expect(row_total(both)).to eq "2,000円"
    click_js("#waive_session_for_both")
    expect(page).not_to have_css("#member-payment-c#{both.id}.member-payment-list__row--waived")
    expect(find("#session-fee-c#{both.id}", visible: :all).value).to eq "800"
    expect(row_total(both)).to eq "2,800円"
    expect(row_total(session_only)).to eq "1,500円" # セッションのみの人は変わらない

    # 個別に変えたバンド額は、共通額を変えても上書きされない(「全員に反映」では上書き)
    set_value("#band-fee-c#{band_only.id}", "2500")
    set_value("#band_fee", "1800")
    expect(row_total(band_only)).to eq "2,500円"
    expect(row_total(both)).to eq "2,600円"
    expect(grand_total).to eq "8,400円" # 1500 + 2600 + 2500 + 1800

    screen_total = grand_total.delete(",円").to_i
    amounts = xlsx_amounts(submit_form_and_fetch_xlsx)
    expect(amounts[:total]).to eq screen_total
    expect(amounts[:body].sum { |band, session, _| band + session }).to eq screen_total
    expect(amounts[:body]).to eq [[0, 1500, 1500], [1800, 800, 2600], [2500, 0, 2500], [1800, 0, 1800]]

    click_js(".member-payment-list__band-fee-apply")
    expect(row_total(band_only)).to eq "1,800円"
    click_js("#waive_session_for_both")
    expect(grand_total).to eq "6,900円" # 1500 + 1800*3
    amounts = xlsx_amounts(submit_form_and_fetch_xlsx)
    expect(amounts[:total]).to eq 6900
  end
end
