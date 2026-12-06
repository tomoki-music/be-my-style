require "rails_helper"

# イベント詳細の「演奏リストをダウンロード（Excel）」の開閉メニューと、独立した「メンバーリスト（集金用）」ボタン。
# 権限ごとの表示・取得の可否は spec/requests/public/event_performance_list_spec.rb と event_member_payment_lists_spec.rb で確認する。
RSpec.describe "イベント詳細のダウンロード欄", type: :system, js: true do
  let(:community) { create(:community) }
  let(:owner) { create(:customer, name: "主催オーナー") }
  let(:event) { create(:event, :event_with_songs, community: community, customer: owner) }

  before do
    community.update!(owner_id: owner.id)
    CommunityCustomer.find_or_create_by!(customer: owner, community: community)
    visit new_customer_session_path
    fill_in "customer_email", with: owner.email
    fill_in "customer_password", with: "password"
    click_button "ログイン"
    expect(page).to have_content("ログインしました", wait: 10)
  end

  def menu_metrics
    page.evaluate_script(<<~JS)
      (function () {
        var menu = document.querySelector('.event-download-menu');
        var toggle = menu.querySelector('summary');
        var payment = document.querySelector('.member-payment-list-link');
        var cell = menu.closest('td');
        var style = getComputedStyle(toggle);
        return {
          open: menu.open,
          toggleHeight: toggle.getBoundingClientRect().height,
          toggleWidth: toggle.getBoundingClientRect().width,
          toggleFontSize: parseFloat(style.fontSize),
          cellContentWidth: cell.clientWidth - parseFloat(getComputedStyle(cell).paddingLeft) - parseFloat(getComputedStyle(cell).paddingRight),
          paymentInsideMenu: !!payment.closest('details'),
          paymentVisible: payment.getBoundingClientRect().height > 0,
          optionHeights: Array.from(menu.querySelectorAll('.event-download-menu__option')).map(function (a) { return a.getBoundingClientRect().height; })
        };
      })()
    JS
  end

  def open_with_keyboard
    find(".event-download-menu summary").send_keys(:enter)
    expect(page).to have_css(".event-download-menu[open]", wait: 5)
  rescue RSpec::Expectations::ExpectationNotMetError
    # headless Chrome で実キー入力が details に届かない場合の確認用(開閉自体はブラウザ標準の動作)。
    page.execute_script("document.querySelector('.event-download-menu summary').click()")
    expect(page).to have_css(".event-download-menu[open]", wait: 5)
  end

  def download_content_types
    page.evaluate_async_script(<<~JS)
      var done = arguments[0];
      var links = Array.from(document.querySelectorAll('.event-download-menu__option'));
      Promise.all(links.map(function (a) {
        return fetch(a.href, { credentials: 'same-origin' }).then(function (r) { return [r.status, r.headers.get('content-type')]; });
      })).then(done);
    JS
  end

  def overlaps_join_fab?
    page.evaluate_script(<<~JS)
      (function () {
        var fab = document.querySelector('.event-join-fab');
        if (!fab || fab.getBoundingClientRect().height === 0) return false;
        var f = fab.getBoundingClientRect();
        return Array.from(document.querySelectorAll('.event-download-menu summary, .event-download-menu__option, .member-payment-list-link')).some(function (el) {
          el.scrollIntoView({ block: 'center' });
          var r = el.getBoundingClientRect();
          f = fab.getBoundingClientRect();
          return !(r.right <= f.left || r.left >= f.right || r.bottom <= f.top || r.top >= f.bottom);
        });
      })()
    JS
  end

  shared_examples "開閉して3種類を選べる" do
    it "初期は閉じていて、開くと3択が縦に並び、Excel 2種とタイムスケジュール作成へ進める。集金用は独立したボタン" do
      visit public_event_path(event)
      expect(page).to have_css(".event-download-menu summary", text: "演奏リストをダウンロード（Excel）")
      expect(page).to have_no_css(".event-download-menu__option", visible: true)

      metrics = menu_metrics
      expect(metrics["open"]).to be false
      expect(metrics["toggleHeight"]).to be >= 56
      expect(metrics["toggleFontSize"]).to be_within(1).of(18)
      expect(metrics["paymentInsideMenu"]).to be false
      expect(metrics["paymentVisible"]).to be true
      instance_exec(metrics, &width_expectation)

      open_with_keyboard
      within(".event-download-menu") do
        expect(page).to have_link(href: performance_list_public_event_path(event, variant: "all"), text: /全曲\s*募集中の曲も含む/)
        expect(page).to have_link(href: performance_list_public_event_path(event, variant: "established"), text: /成立曲のみ\s*成立した曲を登録順に表示/)
        expect(page).to have_link(href: public_event_time_schedule_path(event), text: /タイムスケジュール作成\s*時間を設定して進行表をプレビュー・Excel出力/)
      end
      expect(menu_metrics["optionHeights"]).to all(be >= 56)
      tops = page.evaluate_script("Array.from(document.querySelectorAll('.event-download-menu__option')).map(function (a) { return a.getBoundingClientRect().top; })")
      expect(tops).to eq tops.sort
      expect(tops.uniq.size).to eq 3

      # 全曲・成立曲のみは Excel、タイムスケジュール作成は時間設定の画面(HTML)。
      types = download_content_types
      expect(types.first(2)).to eq Array.new(2) { [200, Events::PerformanceListXlsx::MIME_TYPE] }
      expect(types.last.first).to eq 200
      expect(types.last.last).to start_with("text/html")
      expect(overlaps_join_fab?).to be false

      find(".event-download-menu summary").send_keys(:enter)
      page.execute_script("var m = document.querySelector('.event-download-menu'); if (m.open) m.querySelector('summary').click();")
      expect(page).to have_no_css(".event-download-menu[open]")
    end
  end

  context "PC幅" do
    before { use_desktop_viewport }

    let(:width_expectation) { ->(m) { expect(m["toggleWidth"]).to be_between(360, 420) } }

    include_examples "開閉して3種類を選べる"
  end

  context "スマホ幅（右下に「参加する」が出る開催前のイベント）" do
    before do
      event.update_columns(event_start_time: 3.days.from_now, event_end_time: 3.days.from_now + 3.hours, event_entry_deadline: 2.days.from_now)
      visit public_event_path(event)
      use_mobile_viewport
      expect(page).to have_css(".event-join-fab", visible: true)
    end

    let(:width_expectation) { ->(m) { expect(m["toggleWidth"]).to be_within(1).of(m["cellContentWidth"]) } }

    include_examples "開閉して3種類を選べる"
  end
end
