require "rails_helper"
require "open3"

# 本番の VAPID 鍵を登録するスクリプト(script/ops/bms-check/bms-set-web-push-vapid)を、ダミーの puma.env に対して本物のまま実行する。
# 鍵はスクリプトが openssl で作る。再起動の代わりに、呼ばれた時点の puma.env の状態を記録するコマンドを渡す。
RSpec.describe "bms-set-web-push-vapid", type: :model do
  let(:script) { Rails.root.join("script/ops/bms-check/bms-set-web-push-vapid").to_s }
  let(:pub) { "BUSINESS_WEB_PUSH_VAPID_PUBLIC_KEY" }
  let(:priv) { "BUSINESS_WEB_PUSH_VAPID_PRIVATE_KEY" }

  around do |example|
    Dir.mktmpdir("bms-vapid") do |dir|
      @dir = dir
      example.run
    end
  end

  let(:env_file) { File.join(@dir, "puma.env") }
  let(:restart_log) { File.join(@dir, "restart.log") }
  let(:original) { "OPENAI_API_KEY=dummy-openai-value\nDB_PASSWORD=dummy-db-value\n" }

  before do
    File.write(env_file, original)
    File.chmod(0o600, env_file)
    restart = File.join(@dir, "fake-restart")
    # 再起動の時点で、2つの鍵がどちらも書かれていたかを記録する。
    File.write(restart, "#!/bin/sh\ngrep -c '^BUSINESS_WEB_PUSH_VAPID_' '#{env_file}' >> '#{restart_log}'\n")
    File.chmod(0o755, restart)
    @restart = restart
  end

  def run_script(*args)
    env = { "BMS_VAPID_TEST_ENV_FILE" => env_file, "BMS_VAPID_TEST_RESTART_CMD" => @restart }
    out, status = Open3.capture2e(env, script, *args)
    [out, status.exitstatus]
  end

  def values
    File.read(env_file).lines.to_h { |line| line.chomp.split("=", 2) }
  end

  def restarts
    File.exist?(restart_log) ? File.read(restart_log).split.map(&:to_i) : []
  end

  it "公開鍵・秘密鍵の組を1回で追加し、両方を書いた後に1回だけ再起動する。値は表示しない" do
    out, code = run_script

    expect(code).to eq 0
    expect(out).to include("登録しました", "値は表示しません")
    expect(out).not_to include(values[pub], values[priv])
    expect(values.keys).to eq ["OPENAI_API_KEY", "DB_PASSWORD", pub, priv]
    expect(values.slice("OPENAI_API_KEY", "DB_PASSWORD")).to eq("OPENAI_API_KEY" => "dummy-openai-value", "DB_PASSWORD" => "dummy-db-value")
    expect(restarts).to eq [2]
    expect(File.stat(env_file).mode & 0o777).to eq 0o600
    expect(File.read("#{env_file}.prev")).to eq original
    expect(File.stat("#{env_file}.prev").mode & 0o777).to eq 0o600
  end

  it "登録した鍵は同じ組で、アプリ(web-push)が VAPID の署名・暗号化に使える" do
    run_script
    public_key = values[pub]
    private_key = values[priv]

    public_bytes = Base64.urlsafe_decode64(public_key + "=" * (-public_key.size % 4))
    private_bytes = Base64.urlsafe_decode64(private_key + "=" * (-private_key.size % 4))
    group = OpenSSL::PKey::EC::Group.new("prime256v1")
    derived = group.generator.mul(OpenSSL::BN.new(private_bytes, 2)).to_octet_string(:uncompressed)
    expect([public_bytes.bytesize, private_bytes.bytesize]).to eq [65, 32]
    expect(derived).to eq public_bytes

    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with(pub).and_return(public_key)
    allow(ENV).to receive(:[]).with(priv).and_return(private_key)
    expect(Business::WebPush::Config.enabled?).to be true
    sent = stub_push_service
    WebPush.payload_send(message: "{}", endpoint: BusinessWebPushHelpers::APPLE_ENDPOINT, vapid: Business::WebPush::Config.vapid, **browser_push_keys)
    expect(sent.first[:headers]["authorization"].first).to include("k=#{public_key}")
  end

  it "既に鍵があれば何も変えず、再起動もしない(値は表示しない)" do
    run_script
    before = File.read(env_file)
    File.delete(restart_log)

    out, code = run_script
    expect(code).to eq 3
    expect(out).to include("既に登録があるため変更していません", "あり(87文字)", "あり(43文字)")
    expect(out).not_to include(values[pub], values[priv])
    expect(File.read(env_file)).to eq before
    expect(restarts).to eq []
  end

  it "片方だけ登録されている場合も上書きせずに止まる" do
    File.write(env_file, original + "#{pub}=dummy-public-only\n")

    out, code = run_script
    expect(code).to eq 3
    expect(out).to include("#{pub}=あり", "#{priv}=なし")
    expect(out).not_to include("dummy-public-only")
    expect(File.read(env_file)).to eq original + "#{pub}=dummy-public-only\n"
    expect(restarts).to eq []
  end

  it "--no-restart は登録だけ行い、--status は有無と文字数だけを表示する" do
    out, code = run_script("--status")
    expect([code, out.strip]).to eq [0, "#{pub}=なし / #{priv}=なし"]

    _, code = run_script("--no-restart")
    expect(code).to eq 0
    expect(restarts).to eq []

    out, = run_script("--status")
    expect(out.strip).to eq "#{pub}=あり(87文字) / #{priv}=あり(43文字)"
  end

  it "知らない引数では何もしない" do
    out, code = run_script("--force")
    expect(code).to eq 2
    expect(out).to include("使い方")
    expect(File.read(env_file)).to eq original
  end
end
