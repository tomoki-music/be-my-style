source 'https://rubygems.org'
git_source(:github) { |repo| "https://github.com/#{repo}.git" }

ruby '3.1.2'

# Bundle edge Rails instead: gem 'rails', github: 'rails/rails', branch: 'main'
gem 'rails', '~> 6.1.4'
# Use sqlite3 as the database for Active Record
gem 'sqlite3', '~> 1.4'
# Use Puma as the app server
gem 'puma', '~> 3.11'
# Use SCSS for stylesheets
gem 'sass-rails', '>= 6'
# Transpile app-like JavaScript. Read more: https://github.com/rails/webpacker
gem 'webpacker', '~> 5.0'
# Turbolinks makes navigating your web application faster. Read more: https://github.com/turbolinks/turbolinks
gem 'turbolinks', '~> 5'
# Build JSON APIs with ease. Read more: https://github.com/rails/jbuilder
gem 'jbuilder', '~> 2.7'
# NAKAMA の Web Push(ホーム画面アイコンのバッジ・通知)。VAPID で署名して送る。
gem 'web-push', '~> 3.1'
# web-push が求める openssl(>= 3.0)は Ruby 3.1.2 に同梱の版を使い、デプロイ先で拡張のビルドを要しないようにする。
gem 'openssl', '3.0.0'
# Use Redis adapter to run Action Cable in production
# gem 'redis', '~> 4.0'
# Use Active Model has_secure_password
# gem 'bcrypt', '~> 3.1.7'

# Use Active Storage variant
gem 'image_processing', '~> 1.2'
gem 'selenium-webdriver'

# Reduces boot times through caching; required in config/boot.rb
gem 'bootsnap', '>= 1.4.4', require: false

group :development, :test do
  # Call 'byebug' anywhere in the code to stop execution and get a debugger console
  gem 'byebug', platforms: [:mri, :mingw, :x64_mingw]
  gem 'pry-byebug'
  gem 'pry-rails'
end

group :development do
  # Access an interactive console on exception pages or by calling 'console' anywhere in the code.
  gem 'web-console', '>= 4.1.0'
  # Display performance information such as SQL time and flame graphs for each request in your browser.
  # Can be configured to work on production as well see: https://github.com/MiniProfiler/rack-mini-profiler/blob/master/README.md
  gem 'rack-mini-profiler', '~> 2.0'
  # Spring speeds up development by keeping your application running in the background. Read more: https://github.com/rails/spring
  gem 'spring'
end

group :test do
  # Adds support for Capybara system testing and selenium driver
  gem 'rspec-rails'
  gem "factory_bot_rails"
  gem 'faker'
  gem 'capybara', '>= 3.26'
  # Keep available for older local workflows, but prefer Selenium Manager by default.
  gem 'webdrivers', require: false
  gem 'launchy'
end

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem 'tzinfo-data', platforms: [:mingw, :mswin, :x64_mingw, :jruby]
gem 'devise'
gem 'activeadmin'
gem 'bootstrap', '~> 4.5'
# gem 'bootstrap-sass'
gem 'jquery-rails'
gem 'uglifier'
gem 'kaminari'
# イベントの演奏リスト(.xlsx)出力用
gem 'caxlsx', '~> 4.1'
gem 'bootstrap4-kaminari-views'
gem 'mysql2'
gem 'dotenv-rails'
gem 'devise-i18n'
gem 'haml-rails'
gem 'erb2haml'
gem 'active_hash'
gem "aws-sdk-s3", require: false
gem "net-smtp"
gem "net-pop"
gem "net-imap"
gem 'gmaps4rails'
gem 'geocoder'
gem 'cocoon'
gem "gon"
gem 'listen', '~> 3.3'
gem 'acts-as-taggable-on'
gem 'redcarpet'
gem 'sanitize'
gem 'rouge', '~> 4.2'
gem 'gemoji', '~> 4.1'
gem 'stripe'
gem "rqrcode", "~> 3.1"
