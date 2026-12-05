# start_url は指定せず、これまでどおり追加したページから開く。
# display は standalone にして、ホーム画面のアイコンから Web アプリとして開く(iPhone のアイコンの未読バッジに必要。music/app_badge.js)。
json.name "BeMyStyle"
json.short_name "BeMyStyle"
json.lang "ja"
json.icons [
  { src: image_url("music/bemystyle-app-icon-192.png"), sizes: "192x192", type: "image/png", purpose: "any" },
  { src: image_url("music/bemystyle-app-icon-512.png"), sizes: "512x512", type: "image/png", purpose: "any" }
]
json.display "standalone"
