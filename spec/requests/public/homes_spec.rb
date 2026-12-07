require 'rails_helper'

RSpec.describe "Public::Homes", type: :request do
  describe "GET / (root)" do
    context "未ログインの場合" do
      before { get root_path }

      it "200 OKでゲスト向けLPを表示すること" do
        expect(response.status).to eq 200
      end

      it "「音楽で、世界とつながる。」がヒーローの主役として表示されること" do
        expect(response.body).to include("音楽で、")
        expect(response.body).to include("世界とつながる。")
      end

      it "新規登録CTAが /customers/sign_up を指すこと" do
        expect(response.body).to include(%(href="#{new_customer_registration_path}"))
      end

      it "「AI歌唱診断を試す」CTAが新規登録画面(singingドメイン)を指すこと" do
        expect(response.body).to include(%(href="#{new_singing_customer_registration_path}"))
        expect(new_singing_customer_registration_path).to eq("/singing/sign_up")
      end

      it "「AI歌唱診断を試す」CTAが診断作成画面やログイン画面へ直接遷移しないこと" do
        doc = Nokogiri::HTML(response.body)
        ghost_ctas = doc.css(".glp-btn--ghost")
        expect(ghost_ctas).not_to be_empty
        ghost_ctas.each do |link|
          expect(link["href"]).not_to eq(new_singing_diagnosis_path)
          expect(link["href"]).not_to eq(new_customer_session_path)
        end
      end

      it "ヘッダーに既存会員向けログインボタンが表示され、ログイン画面(new_customer_session_path)へ遷移すること" do
        doc = Nokogiri::HTML(response.body)
        login_link = doc.at_css(".glp-nav-login")
        expect(login_link).to be_present
        expect(login_link["href"]).to eq(new_customer_session_path)
      end

      it "ファーストビュー(Hero)にも既存会員向けログイン導線が表示され、ログイン画面(new_customer_session_path)へ遷移すること" do
        doc = Nokogiri::HTML(response.body)
        hero_login_link = doc.at_css(".glp-hero-login-link")
        expect(hero_login_link).to be_present
        expect(hero_login_link["href"]).to eq(new_customer_session_path)
        expect(hero_login_link.text).to include("ログインはこちら")
      end

      it "フッターのコミュニティリンクがコミュニティ一覧(public_communities_path)を指すこと" do
        expect(response.body).to include(%(href="#{public_communities_path}"))
      end

      it "フッターのイベントリンクがイベント一覧(public_events_path)を指すこと" do
        expect(response.body).to include(%(href="#{public_events_path}"))
      end

      it "オフラインイベントの開催地域(埼玉中心・一部東京)とオンライン全国対応が明記されていること" do
        expect(response.body).to include("埼玉県を中心に開催")
        expect(response.body).to include("東京都内で開催する場合があります")
        expect(response.body).to include("全国")
      end

      it "感情的な中核メッセージ(一人では出会えなかった仲間と、音楽と、未来へ)が表示されること" do
        expect(response.body).to include("一人では出会えなかった")
        expect(response.body).to include("仲間と、音楽と、未来へ。")
      end

      it "AIが主役に戻っていないこと(ヒーローで巨大なAI表示がなく、Journeyでも手段として扱われること)" do
        expect(response.body).not_to include(%(class="glp-score-num"))
        expect(response.body).to include("AIは、自分を知るための手段のひとつ")
      end

      it "Journeyが歌う・演奏するから始まり、AI診断を手段として2番目に扱う順序で表示されること" do
        idx_step1 = response.body.index("好きな音楽を、今の自分のまま楽しむことから。")
        idx_step2 = response.body.index("AI歌唱診断などを通じて、自分の特徴や成長のきっかけを知る。")
        idx_step3 = response.body.index("コミュニティで、同じ音楽を楽しむ人とつながる。")
        idx_step4 = response.body.index("オンライン交流やオフラインイベントへ参加する。")
        idx_step5 = response.body.index("挑戦・成長・応援が、日常に広がっていく。")
        [idx_step1, idx_step2, idx_step3, idx_step4, idx_step5].each { |idx| expect(idx).not_to be_nil }
        expect([idx_step1, idx_step2, idx_step3, idx_step4, idx_step5]).to eq([idx_step1, idx_step2, idx_step3, idx_step4, idx_step5].sort)
      end

      it "利用料金(基本無料・イベント別途参加費・有料オプション任意)が明記されていること" do
        expect(response.body).to include("基本利用は無料")
        expect(response.body).to include("イベントごとに別途参加費")
        expect(response.body).to include("有料オプションへの加入は任意")
      end

      it "FAQに料金に関する質問と回答が含まれること" do
        expect(response.body).to include("利用料金はかかりますか？")
        expect(response.body).to include("基本機能は無料でご利用いただけます")
      end
    end

    context "ログイン済みの場合" do
      let!(:customer) { create(:customer, :customer_with_parts) }

      before do
        sign_in customer
        get root_path
      end

      it "本文は ① コミュニティ → ② イベント の順の2ステップだけで、紹介用の画像・キャッチコピーを出さないこと" do
        doc = Nokogiri::HTML(response.body)

        expect(response.status).to eq 200
        expect(doc.css(".member-home-step").map { |s| s["id"] }).to eq %w[community-step event-step]
        expect(doc.css(".member-home-step__eyebrow").map { |e| e.text.squish }).to eq ["STEP 1", "STEP 2"]
        expect(doc.css(".member-home-step__title").map { |t| t.text.squish }).to eq %w[コミュニティに参加 参加したコミュニティのイベントに参加]
        expect(doc.at_css("#my-projects, #my-communities, #upcoming-events")).to be_nil
        expect(response.body).not_to include("世界とつながる。")
        expect(response.body).not_to include("public-top2")
        expect(doc.at_css(".slider, .parallax, .top-cta, .owners-container")).to be_nil
        expect(response.body).not_to include("BeMyStyleへのご意見・ご相談はこちら")
      end

      it "共通ヘッダーは維持し、ご意見BOX・ログアウトはヘッダーから使えること" do
        doc = Nokogiri::HTML(response.body)

        expect(doc.at_css(".customer-menu-pc")).to be_present
        expect(doc.css(%(a[href="#{new_public_customer_feedback_path}"]))).not_to be_empty
        expect(doc.css(%(form[action="#{destroy_customer_session_path}"]))).not_to be_empty
      end
    end

    context "未ログインの場合はご意見・ご相談BOX導線を表示しないこと" do
      before { get root_path }

      it "ゲスト向けTOPに補助導線が出ないこと" do
        expect(response.body).not_to include("BeMyStyleへのご意見・ご相談はこちら")
      end

      it "ログイン後ホームの一覧を出さないこと" do
        expect(response.body).not_to include("member-home")
      end
    end
  end

  describe "GET / (① コミュニティに参加 → ② イベントに参加)" do
    include ActiveSupport::Testing::TimeHelpers

    let(:music_domain) { Domain.find_or_create_by!(name: "music") }
    let(:business_domain) { Domain.find_or_create_by!(name: "business") }
    let(:organizer) { create(:customer) }
    let(:customer) { create(:customer).tap { |c| CustomerDomain.create!(customer: c, domain: business_domain) } }

    def music_community!(name)
      create(:community, name: name, domain: music_domain, owner: organizer)
    end

    def join!(community)
      CommunityCustomer.create!(community: community, customer: customer)
    end

    def event!(name, start_at, community:, end_at: start_at + 2.hours, place: "MMMstudio")
      create(:event, :event_with_songs, event_name: name, place: place, community: community,
        event_start_time: start_at, event_end_time: end_at, event_entry_deadline: start_at - 1.hour)
    end

    def doc
      Nokogiri::HTML(response.body)
    end

    def step(id)
      doc.at_css("##{id}")
    end

    def event_titles
      doc.css("#event-step .index-card__title").map { |title| title.text.squish }
    end

    before { sign_in customer }

    context "音楽コミュニティに未参加" do
      it "① は「コミュニティを探す」を主ボタンにし、② は参加後の流れだけを案内してイベントを出さないこと" do
        other = music_community!("よそのサークル")
        event!("よそのセッション", 2.days.from_now, community: other)

        get root_path

        expect(step("community-step")["class"]).to include("is-current")
        primary = step("community-step").at_css("a.member-home-step__primary")
        expect(primary.text.squish).to eq "コミュニティを探す"
        expect(primary["href"]).to eq public_communities_path
        expect(step("community-step").css(".member-home-community")).to be_empty
        expect(step("event-step").css(".member-home-guide li").size).to eq 3
        expect(step("event-step").css(".index-card")).to be_empty
        expect(response.body).not_to include("よそのセッション")
        expect(step("event-step").at_css(%(a[href="#{public_events_path(status: "upcoming")}"])).text).to eq "ほかのイベントも見る"
      end
    end

    context "参加申請中だけ" do
      it "申請中を参加済みとして扱わず、承認待ちとして見せ、申請先のイベントも出さないこと" do
        applied = music_community!("申請先サークル")
        Permit.create!(community: applied, customer: customer)
        event!("申請先のセッション", 2.days.from_now, community: applied)

        get root_path

        expect(step("community-step").at_css("a.member-home-step__primary").text.squish).to eq "コミュニティを探す"
        pending = step("community-step").at_css(".member-home-community--pending")
        expect(pending.at_css(".member-home-community__name").text).to eq "申請先サークル"
        expect(pending.at_css(".member-home-community__status").text.squish).to eq "承認待ち"
        expect(step("community-step").text).not_to include("参加中のコミュニティ")
        expect(step("event-step").css(".member-home-guide li")).not_to be_empty
        expect(response.body).not_to include("申請先のセッション")
      end
    end

    context "1件に参加" do
      it "① に参加中のコミュニティ名と詳細リンクを出し、② にそのコミュニティのイベントを開始順に出すこと" do
        travel_to(Time.zone.parse("2026-12-07 12:00")) do
          club = music_community!("駅前セッションの会")
          join!(club)
          other = music_community!("よそのサークル")
          event!("終わったセッション", 2.days.ago, community: club)
          event!("来週のセッション", 7.days.from_now, community: club)
          event!("開催中のセッション", 1.hour.ago, end_at: 1.hour.from_now, community: club)
          tomorrow = event!("明日のセッション", Time.zone.parse("2026-12-08 18:30"), community: club, place: "駅前スタジオA")
          event!("よそのセッション", 1.day.from_now, community: other)

          get root_path

          expect(step("event-step")["class"]).to include("is-current")
          community = step("community-step").at_css(".member-home-community")
          expect(community.at_css(".member-home-community__name").text).to eq "駅前セッションの会"
          expect(community.at_css(".member-home-community__status").text.squish).to eq "参加中"
          expect(community.at_css(%(a[href="#{public_community_path(club)}"]))).to be_present
          expect(step("community-step").at_css("a.member-home-step__primary")).to be_nil
          expect(step("community-step").at_css(%(a[href="#{public_communities_path}"])).text).to eq "ほかのコミュニティを探す"

          expect(event_titles).to eq ["開催中のセッション", "明日のセッション", "来週のセッション"]
          expect(response.body).not_to include("よそのセッション")
          expect(response.body).not_to include("終わったセッション")
          card = step("event-step").at_css("#home-event-#{tomorrow.id}")
          expect(card.at_css("time.index-card__date").text.squish).to eq "2026年12月8日(火) 18:30"
          expect(card.at_css(".index-card__meta").text.squish).to eq "駅前スタジオA 駅前セッションの会"
          expect(card.at_css(%(.index-card__title a[href="#{public_event_path(tomorrow)}"]))).to be_present
          expect(card.at_css(%(.index-card__actions a[href="#{public_event_path(tomorrow)}"])).text).to eq "イベント詳細へ"
          expect(doc.css("a a, a button, button a")).to be_empty

          get public_event_path(tomorrow)
          expect(response).to have_http_status(:ok)
        end
      end

      it "運営しているコミュニティは「運営」と表示すること" do
        club = create(:community, name: "自分のサークル", domain: music_domain, owner: customer)
        join!(club)

        get root_path

        expect(step("community-step").at_css(".member-home-community__status").text.squish).to eq "運営"
      end
    end

    context "複数に参加" do
      it "どれかの参加先が主催・共同開催するイベントを1件ずつ、開始日時・id 順に最大5件出すこと" do
        a = music_community!("Aサークル")
        b = music_community!("Bサークル")
        outsider = music_community!("よそのサークル")
        [a, b].each { |community| join!(community) }

        start_at = 3.days.from_now.change(hour: 19)
        cohosted = event!("AとBの合同セッション", start_at, community: a)
        cohosted.event_communities.create!(community: b)
        same_time = event!("Bの同時刻セッション", start_at, community: b)
        hosted_by_outsider = event!("よそ主催・B共催", 1.day.from_now, community: outsider)
        hosted_by_outsider.event_communities.create!(community: b)
        event!("よそだけのセッション", 1.hour.from_now, community: outsider)
        rest = Array.new(4) { |i| event!("Aの練習会#{i}", (10 + i).days.from_now, community: a) }

        get root_path

        expect(step("community-step").css(".member-home-community__name").map(&:text)).to contain_exactly("Aサークル", "Bサークル")
        expect(step("community-step").text).to include("2件")
        expected_same_time = [cohosted, same_time].sort_by(&:id).map(&:event_name)
        expect(event_titles).to eq ["よそ主催・B共催", *expected_same_time, rest[0].event_name, rest[1].event_name]
        expect(event_titles.count("AとBの合同セッション")).to eq 1
        expect(response.body).not_to include("よそだけのセッション")
      end

      it "① は8件＋ほかN件の表示上限で、② は表示外(9件目)の参加先が主催するイベントも含めること" do
        communities = Array.new(9) do |i|
          music_community!("サークル#{i + 1}").tap do |community|
            join!(community)
            community.update_columns(updated_at: (i + 1).days.ago)
          end
        end
        ninth = communities.last
        nearest = event!("9件目主催の直近セッション", 1.hour.from_now, community: ninth)
        later = event!("サークル1の練習会", 2.days.from_now, community: communities.first)

        get root_path

        names = step("community-step").css(".member-home-community__name").map(&:text)
        expect(names.size).to eq 8
        expect(names).not_to include(ninth.name)
        expect(step("community-step").text).to include("9件")
        expect(step("community-step").at_css(".member-home-step__note").text.squish).to eq "ほか1件のコミュニティに参加しています。"
        expect(event_titles).to eq [nearest.event_name, later.event_name]
      end
    end

    context "参加先の開催予定が0件" do
      it "空の案内を出し、ほかのイベント一覧への補助リンクは残すこと" do
        club = music_community!("静かなサークル")
        join!(club)
        event!("過去のセッション", 3.days.ago, community: club)
        event!("よそのセッション", 1.day.from_now, community: music_community!("よそのサークル"))

        get root_path

        expect(step("event-step").at_css(".member-home__empty").text.squish).to eq "参加中のコミュニティで、現在予定されているイベントはありません"
        expect(step("event-step").css(".index-card")).to be_empty
        expect(response.body).not_to include("よそのセッション")
        expect(step("event-step").at_css(%(a[href="#{public_events_path(status: "upcoming")}"])).text).to eq "ほかのイベントも見る"
      end
    end

    context "Business(NAKAMA)への導線" do
      it "音楽側のホームには Business コミュニティ・プロジェクト・NAKAMA への導線を出さず、NAKAMA のホームでは従来どおり出すこと" do
        business = create(:community, name: "企画の会", domain: business_domain, owner: organizer)
        CommunityCustomer.create!(community: business, customer: customer)
        Permit.create!(community: create(:community, name: "申請中の企画会", domain: business_domain, owner: organizer), customer: customer)
        project = Project.create!(community: business, customer: organizer, title: "サイト制作")
        ProjectMember.create!(project: project, customer: customer)

        get root_path

        expect(response.body).not_to include("企画の会")
        expect(response.body).not_to include("申請中の企画会")
        expect(response.body).not_to include("サイト制作")
        expect(response.body).not_to match(/Business|NAKAMA/)
        expect(doc.css(%(a[href^="/business"]))).to be_empty
        expect(step("community-step").at_css("a.member-home-step__primary")).to be_present

        get business_root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("企画の会")
        expect(response.body).to include("サイト制作")
        get business_community_path(business)
        expect(response).to have_http_status(:ok)
        get business_project_path(project)
        expect(response).to have_http_status(:ok)
      end
    end

    it "未ログインのトップには会員向けのイベント情報を出さないこと" do
      sign_out customer
      club = music_community!("駅前セッションの会")
      event!("内輪のセッション", 2.days.from_now, community: club, place: "秘密のスタジオ")

      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("member-home")
      expect(response.body).not_to include("内輪のセッション")
      expect(response.body).not_to include("秘密のスタジオ")
    end
  end

  describe "GET /public/homes/about" do
    let!(:customer) { create(:customer, :customer_with_parts) }

    before do
      sign_in customer
      get public_homes_about_path
    end

    it "イベント参加方法を実際の画面と同じ項目名・ボタン名で案内すること" do
      doc = Nokogiri::HTML(response.body)
      guide = doc.at_css("#event-join-guide")
      expect(guide).to be_present
      expect(guide.css(".event-join-guide__step").size).to eq 4
      %w[「楽曲」 「参加確認画面へ」 「参加する」 「削除」 「みんなのリクエスト」].each do |label|
        expect(guide.text).to include(label)
      end
    end

    it "取消期限を実装と同じ「開始時刻の7日前より前」で案内すること" do
      expect(response.body).to include("イベント開始時刻の7日前より前なら")
    end

    it "はじめ方の「イベントに参加」から参加方法へ移動できること" do
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css(".step-timeline a[href='#event-join-guide']")).to be_present
    end
  end
end
