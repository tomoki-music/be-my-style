require "rails_helper"

RSpec::Matchers.define_negated_matcher :not_have_enqueued_job, :have_enqueued_job
RSpec::Matchers.define_negated_matcher :not_have_enqueued_mail, :have_enqueued_mail

# NAKAMA の通知の初期状態。新規登録した人は、メール通知・画面内の通知ともにオンで始まる。
# 設定を保存していない人も同じ初期状態(画面内オン・メールは従来のメール受信設定 confirm_mail を引き継ぐ。既定値はオン)。
# 本人が保存したオフはそのまま。端末への通知(Web Push)は、本人が通知設定の画面で許可・登録した端末にだけ送る。
RSpec.describe "Business 通知の初期状態", type: :request do
  include ActiveJob::TestHelper

  let!(:business_domain) { Domain.find_or_create_by!(name: "business") }
  let(:follower) { create(:customer, name: "フォローする人", domain_name: "business") }

  def register(email)
    post business_customer_registration_path, params: {
      customer: { email: email, password: "password", password_confirmation: "password", name: "新しい人" }
    }
    customer = Customer.find_by!(email: email)
    customer.confirm
    customer.update!(onboarding_done: true)
    customer
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def follow(target)
    sign_in follower
    post business_customer_relationships_path(target)
    sign_out follower
  end

  before { stub_business_web_push_env }

  it "新規登録直後: 設定は未作成のまま、メール・画面内ともオン。設定画面もオンと表示し、端末への通知の操作を出す" do
    newcomer = register("newcomer@example.com")
    expect(newcomer.business_notification_setting).to be_nil
    expect(newcomer.business_email_notifications_enabled?).to be true
    expect(newcomer.business_in_app_notifications_enabled?).to be true

    sign_in newcomer
    get business_notification_setting_path
    expect(page.css(".notification-settings__status strong").map(&:text)).to eq %w[オン オン]
    expect(page.at_css("#business_notification_setting_email_enabled")["checked"]).to be_present
    expect(page.at_css("#business_notification_setting_in_app_enabled")["checked"]).to be_present
    # 端末への通知は、ボタンを押してブラウザ・OS の許可を得てから登録する(画面を開いただけでは登録しない)。
    expect(page.at_css("[data-push-subscribe]")).to be_present
    expect(BusinessPushSubscription.where(customer_id: newcomer.id)).to be_empty
  end

  it "新規登録直後: 通知はメールと画面内に届き、端末を登録していなければ Web Push は送らない" do
    newcomer = register("newcomer2@example.com")

    expect { follow(newcomer) }
      .to have_enqueued_mail(CustomerMailer, :business_follow_mail)
      .and not_have_enqueued_job(Business::WebPushDeliveryJob)
    notification = Notification.find_by!(visited_id: newcomer.id, action: "follow")
    expect(notification.hidden_in_app).to be false

    sign_in newcomer
    get business_notifications_path
    expect(page.at_css(".ba-notifications").text).to include("フォローする人がフォローしました")
  end

  it "新規登録後に端末を登録すると、その端末へ Web Push を送る" do
    newcomer = register("newcomer3@example.com")
    create_push_subscription(newcomer)

    expect { follow(newcomer) }.to have_enqueued_job(Business::WebPushDeliveryJob)
  end

  it "設定が未作成の既存会員も同じ初期状態(画面内オン・メールは confirm_mail を引き継ぎ、既定はオン)" do
    existing = create(:customer, domain_name: "business", onboarding_done: true)
    expect(existing.business_notification_setting).to be_nil
    expect([existing.business_email_notifications_enabled?, existing.business_in_app_notifications_enabled?]).to eq [true, true]

    expect { follow(existing) }.to have_enqueued_mail(CustomerMailer, :business_follow_mail)
  end

  it "設定が未作成でも、従来のメール受信設定をオフにしていた会員にはメールを送らない(画面内はオン)" do
    opted_out = create(:customer, domain_name: "business", onboarding_done: true, confirm_mail: false)

    expect { follow(opted_out) }.not_to have_enqueued_mail(CustomerMailer, :business_follow_mail)
    expect(Notification.find_by!(visited_id: opted_out.id, action: "follow").hidden_in_app).to be false
  end

  it "本人が保存したオフは維持し、音楽側の設定(confirm_mail)は変えない" do
    existing = create(:customer, domain_name: "business", onboarding_done: true, confirm_mail: true)
    BusinessNotificationSetting.create!(customer: existing, email_enabled: false, in_app_enabled: false)
    create_push_subscription(existing)

    expect { follow(existing) }
      .to not_have_enqueued_mail(CustomerMailer, :business_follow_mail)
      .and not_have_enqueued_job(Business::WebPushDeliveryJob) # 画面内オフの通知は Push も送らない
    expect(Notification.find_by!(visited_id: existing.id, action: "follow").hidden_in_app).to be true
    expect(existing.reload.confirm_mail).to be true
  end
end
