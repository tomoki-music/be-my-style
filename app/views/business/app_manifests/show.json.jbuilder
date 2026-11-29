json.id business_root_path
json.name "NAKAMA"
json.short_name "NAKAMA"
json.description Business::HeaderHelper::NAKAMA_PAGE_DESCRIPTION
json.lang "ja"
json.start_url business_root_path
# NAKAMA の画面(/business 以下)だけを Web アプリとして開く。音楽側の画面は従来どおりブラウザで開く。
json.scope business_root_path
json.display "standalone"
json.theme_color Business::AppBadgeHelper::THEME_COLOR
json.background_color "#ffffff"
json.icons [
  { src: image_url("business/nakama-app-icon-192.png"), sizes: "192x192", type: "image/png", purpose: "any" },
  { src: image_url("business/nakama-app-icon-512.png"), sizes: "512x512", type: "image/png", purpose: "any" }
]
