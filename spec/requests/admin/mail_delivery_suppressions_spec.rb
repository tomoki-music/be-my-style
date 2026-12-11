require "rails_helper"

RSpec.describe "Admin::MailDeliverySuppressions", type: :request do
  let(:admin) { create(:admin) }
  let(:customer) { create(:customer, name: "停止中の人") }
  let!(:suppression) do
    MailDeliverySuppression.create!(
      email_digest: MailDeliverySuppressions.email_digest(customer.email), customer: customer,
      reason: "直近30日以内に別々の3通が宛先側の理由で配信できませんでした（最後: 5.1.1 宛先のメールアドレスが存在しない）",
      failure_count: 3, last_status_code: "5.1.1",
      last_failed_at: Time.zone.parse("2026-12-10 21:15"), suppressed_at: Time.zone.parse("2026-12-10 21:15")
    )
  end

  it "未ログインでは一覧も解除も使えないこと" do
    get admin_mail_delivery_suppressions_path
    expect(response).to redirect_to(new_admin_session_path)

    patch release_admin_mail_delivery_suppression_path(suppression)
    expect(suppression.reload).to be_active
  end

  it "一般ユーザー(Customer)では解除できないこと" do
    sign_in customer
    patch release_admin_mail_delivery_suppression_path(suppression)

    expect(response).to redirect_to(new_admin_session_path)
    expect(suppression.reload).to be_active
  end

  describe "管理者ログイン済み" do
    # 会員編集画面は既存の Admin::CustomersController の前提(会員のログインも必要)に合わせる。
    before do
      sign_in FactoryBot.create(:customer)
      sign_in admin
    end

    it "Web(Puma)側で読めている案内メールの送信経路と、設定不足の理由(キー名だけ)を出すこと" do
      stub_settings(announcement_route_settings(scope: nil))
      get admin_mail_delivery_suppressions_path
      expect(response.body).to include("従来の Gmail（配送通知は専用受信箱に戻りません）")

      stub_settings(announcement_route_settings(scope: "probe"))
      get admin_mail_delivery_suppressions_path
      expect(response.body).to include("運営用の確認メールだけ専用経路")

      stub_settings(announcement_route_settings(scope: "announcements").merge("ANNOUNCEMENT_SMTP_PASSWORD" => ""))
      get admin_mail_delivery_suppressions_path
      expect(response.body).to include("案内4種と確認メールを専用経路", "設定不足のため Gmail で送信中", "ANNOUNCEMENT_SMTP_PASSWORD(未設定)")
      expect(response.body).not_to include("sv00000.xserver.example", "bounce@be-my-style.jp")
    end

    it "記録のみの状態では、その旨と停止条件に達した宛先を出すこと" do
      get admin_mail_delivery_suppressions_path

      expect(response.body).to include("記録のみ", "停止条件に達した宛先", "記録のみ（送信中）")
      expect(response.body).not_to include("送信抑止: 有効")
    end

    it "照合できた最終失敗と、受信箱の取り込み状況を出し、メールアドレスは出さないこと" do
      delivery = MailDelivery.create!(message_id: "m-1@be-my-style.com", email_digest: suppression.email_digest, customer: customer,
                                      kind: "deadline_reminder", mail_ref: "deadline_reminder/delivery-1",
                                      sent_at: Time.zone.parse("2026-12-09 10:00"))
      MailDeliveryFailure.create!(mail_delivery: delivery, email_digest: delivery.email_digest, mail_ref: delivery.mail_ref,
                                  status_code: "5.2.2", failed_at: Time.zone.parse("2026-12-09 10:05"))
      MailDeliveryInboxCursor.create!(mailbox_key: "k", last_uid: 12, last_polled_at: Time.zone.parse("2026-12-11 09:00"),
                                      last_succeeded_at: Time.zone.parse("2026-12-11 09:00"),
                                      last_result: "status=ok fetched=2 recorded=1 not_dsn=1")

      get admin_mail_delivery_suppressions_path

      expect(response.body).to include("照合できた最終失敗", "締め切りリマインド", "5.2.2 宛先のメールボックスが満杯",
                                       "status=ok fetched=2 recorded=1 not_dsn=1")
      expect(response.body).not_to include(customer.email)
    end

    it "停止中の一覧に停止理由・最終失敗日時・解除ボタンを出し、メールアドレスは出さないこと" do
      enforce_mail_delivery_suppression!
      get admin_mail_delivery_suppressions_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("送信抑止: 有効", "停止中の人", "5.1.1 宛先のメールアドレスが存在しない", "2026/12/10 21:15", "解除")
      expect(response.body).not_to include(customer.email)
    end

    it "解除すると解除済みになり、解除者と解除時刻(以後の判定の起点)を残すこと" do
      patch release_admin_mail_delivery_suppression_path(suppression)

      expect(response).to redirect_to(admin_mail_delivery_suppressions_path)
      expect(suppression.reload).to be_released
      expect(suppression.released_by_admin_id).to eq(admin.id)
      expect(suppression.count_from).to eq(suppression.released_at)

      get admin_mail_delivery_suppressions_path(status: "released")
      expect(response.body).to include("停止中の人")
    end

    it "会員編集画面に状態を出し、そこから解除すると会員編集画面へ戻ること" do
      enforce_mail_delivery_suppression!
      get edit_admin_customer_path(customer)
      expect(response.body).to include("案内メールの配信停止", "停止中", "5.1.1 宛先のメールアドレスが存在しない")

      patch release_admin_mail_delivery_suppression_path(suppression, from: "customer")

      expect(response).to redirect_to(edit_admin_customer_path(customer))
      follow_redirect!
      expect(response.body).to include("停止していません")
    end

    it "会員のアドレスが変わった後は、会員編集画面に旧アドレスの停止を出さないこと" do
      customer.update_columns(email: "changed-#{customer.id}@example.com")

      get edit_admin_customer_path(customer)

      expect(response.body).to include("停止していません")
    end
  end
end
