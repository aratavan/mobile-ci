#!/usr/bin/env ruby
# Guided FIRST submission of one app to the App Store and Google Play.
# Runs every step a script can do, and stops at each console-only step with the
# answers to paste (from store/SUBMIT.md). Progress is saved: run it again to resume.
#
# Usage (from anywhere, in YOUR account, with ~/.aratavan-ci/shared.env filled in):
#   ruby <mobile-ci>/scripts/first-submit.rb <app-dir> [ios|android]
#   STORE_DEMO_PASSWORD=... ruby ...   # only if the app needs a reviewer login
#
# Nothing is ever submitted for review or released without you typing "yes".
require_relative "store-kit"
require "fileutils"
require "io/console"
$stdout.sync = true

CI_DIR = File.expand_path("..", __dir__)
SECRETS = File.join(Dir.home, ".aratavan-ci")

app_dir = File.expand_path(ARGV[0] || abort("Usage: ruby first-submit.rb <app-dir> [ios|android]"))
only = ARGV[1]
abort "Second argument must be ios or android" if only && !%w[ios android].include?(only)
abort "STOP  #{SECRETS}/shared.env not found (see README Part A step 5)" unless File.file?(File.join(SECRETS, "shared.env"))

s = StoreKit.run(app_dir) # check + regenerate; exits on any problem
a = s["app"]
platforms = Array(a["platforms"]) & (only ? [only] : %w[ios android])
state_file = File.join(app_dir, "store", ".first-submit-done")
done = File.file?(state_file) ? File.readlines(state_file, chomp: true) : []

if s.dig("review", "login_required") && ENV["STORE_DEMO_PASSWORD"].to_s.empty?
  abort "STOP  review.login_required is true: run again with STORE_DEMO_PASSWORD=<reviewer password> set."
end

# Values the fastlane lanes read. Secrets come from shared.env inside the shell.
lane_env = {
  "APP_DIR" => app_dir, "BUNDLE_ID" => a["bundle_id"], "APP_NAME" => a["name"], "APP_VERSION" => a["version"],
  "APPLE_LOCALE" => s.dig("locales", "apple").to_s,
  "STORE_COUNTRIES" => Array(s.dig("pricing", "countries")).join(","),
  "STORE_USES_ENCRYPTION" => (s.dig("security", "uses_non_exempt_encryption") == true).to_s,
  "STORE_THIRD_PARTY_CONTENT" => (s.dig("content", "third_party_content") == true).to_s,
  "LANG" => "en_US.UTF-8", "LC_ALL" => "en_US.UTF-8", "FASTLANE_SKIP_UPDATE_CHECK" => "1"
}
LOAD_SECRETS = <<~SH
  set -euo pipefail
  source "$HOME/.aratavan-ci/shared.env"
  export APPLE_TEAM_ID ASC_KEY_ID ASC_ISSUER_ID MATCH_GIT_URL MATCH_PASSWORD
  if [[ -f "${ASC_KEY_P8_FILE:-}" ]]; then export ASC_KEY_P8_BASE64="$(base64 < "$ASC_KEY_P8_FILE" | tr -d '\\n')"; fi
  if [[ -f "${PLAY_JSON_KEY_FILE:-}" ]]; then export PLAY_JSON_KEY="$(cat "$PLAY_JSON_KEY_FILE")"; fi
SH

def sh(env, script, dir: CI_DIR)
  puts "  $ #{script.lines.last.strip}"
  system(env, "bash", "-c", LOAD_SECRETS + script, chdir: dir) || raise("command failed")
end

def ask(prompt)
  print prompt
  ($stdin.gets || "q").strip.downcase
end

def aab_path(app_dir)
  File.join(app_dir, "build/app/outputs/bundle/release/app-release.aab")
end

sheet = "store/SUBMIT.md"
steps = []
step = ->(id, platform, title, manual: nil, confirm: false, &run) { steps << { id: id, platform: platform, title: title, manual: manual, confirm: confirm, run: run } }

# --- Android, part 1: Play needs the app record and a hand-made first upload before any API works
step.("android-keystore", "android", "Create the Android upload key") do
  if File.file?(File.join(SECRETS, "keystores", "#{a["short_name"]}.jks"))
    puts "  already exists, skipping"
  else
    sh({}, "bash scripts/new-android-keystore.sh #{a["short_name"]}")
  end
end
step.("android-create", "android", "Create the app in Play Console",
      manual: "Open https://play.google.com/console → Create app. Answers: #{sheet} → 'Google Play Console' → 1.")
step.("android-aab", "android", "Build the first signed AAB (build number 1)") do
  gradle = Dir[File.join(app_dir, "android/app/build.gradle{,.kts}")].first
  unless gradle && File.read(gradle).include?("key.properties")
    raise "android/app/build.gradle(.kts) has no release signing from key.properties. Add it (mobile-ci README, Part B step 2)"
  end
  props = File.read(File.join(SECRETS, "keystores", "#{a["short_name"]}.properties")).scan(/^(\w+)=(.*)$/).to_h
  kp = File.join(app_dir, "android", "key.properties")
  File.write(kp, "storePassword=#{props["STORE_PASSWORD"]}\nkeyPassword=#{props["KEY_PASSWORD"]}\n" \
                 "keyAlias=#{props["KEY_ALIAS"]}\nstoreFile=#{File.join(SECRETS, "keystores", "#{a["short_name"]}.jks")}\n")
  begin
    sh({}, "flutter build appbundle --release --build-name #{a["version"]} --build-number 1", dir: app_dir)
  ensure
    FileUtils.rm_f(kp) # CI writes its own; keep passwords off disk in the repo
  end
  puts "  AAB: #{aab_path(app_dir)}"
end
step.("android-first-upload", "android", "Upload that AAB to Internal testing by hand",
      manual: "Upload #{aab_path(app_dir)}. Steps: #{sheet} → 'Google Play Console' → 2.")

# --- iOS, part 1
step.("ios-create", "ios", "Register the bundle ID and create the App Store Connect app") do
  user = ENV["FASTLANE_USER"].to_s
  user = ask("  Apple ID email (Admin or App Manager in App Store Connect): ") if user.empty?
  puts "  fastlane may ask for your Apple ID password and a 2-factor code. Type them yourself."
  sh(lane_env.merge("FASTLANE_USER" => user), "fastlane ios create_app")
end
step.("ios-certs", "ios", "Create the signing certificate and profile (match)") do
  sh({}, "bash scripts/ios-certs-init.sh #{a["bundle_id"]}")
end
step.("ios-testflight-group", "ios", "Create a TestFlight internal group",
      manual: "App Store Connect → your app → TestFlight → Internal Testing → (+) → name it 'Team', turn on automatic distribution, add testers.")

# --- Both: CI takes over builds from here
step.("ci-workflow", "both", "Add the release workflow and push secrets to the app repo") do
  wf = File.join(app_dir, ".github", "workflows", "release.yml")
  unless File.file?(wf)
    FileUtils.mkdir_p(File.dirname(wf))
    text = File.read(File.join(CI_DIR, "templates", "release.yml")).sub("com.aratavan.CHANGE_ME", a["bundle_id"])
    text = text.sub("# build_ios: false ", "build_ios: false   ") unless Array(a["platforms"]).include?("ios")
    File.write(wf, text)
    puts "  wrote #{wf}. Commit and push it before the next step."
  end
  sh({}, "bash scripts/push-secrets.sh #{a["repo"]} #{a["short_name"]}#{Array(a["platforms"]).include?("android") ? "" : " --ios-only"}")
end
step.("ci-release", "both", "Tag v#{a["version"]} so CI builds and uploads (TestFlight + Play internal)", confirm: true) do
  sh({}, "git tag v#{a["version"]} && git push origin v#{a["version"]}", dir: app_dir)
  puts "  Watch the repo's Actions tab. TestFlight takes 10-30 minutes to process the build."
end
step.("ci-wait", "both", "Wait for CI to finish",
      manual: "Actions run is green, and (iOS) the build shows as processed in TestFlight.")

# --- iOS, part 2
step.("ios-metadata", "ios", "Upload App Store listing, screenshots, age rating, review contact, price, countries") do
  sh(lane_env, "fastlane ios upload_metadata")
end
step.("ios-privacy", "ios", "Fill in App Privacy",
      manual: "#{sheet} → 'App Store Connect' → 'App Privacy' and 'Pricing and Availability'.")

# --- Android, part 2
step.("android-metadata", "android", "Upload Play listing text, icon, feature graphic, screenshots") do
  sh(lane_env, "fastlane android upload_metadata")
end
step.("android-content", "android", "Fill in App content, Store settings and Countries",
      manual: "#{sheet} → 'Google Play Console' → 3, 4 and 5.")

# --- Pro in-app purchase (console only; fastlane can't create products)
if StoreKit.pro?(s)
  step.("android-pro", "android", "Create the Pro in-app product on Play",
        manual: "#{sheet} → 'Google Play Console' → 4b. Then test a purchase with a license tester.")
  step.("ios-pro", "ios", "Create the Pro in-app purchase on the App Store and attach it to the version",
        manual: "#{sheet} → 'App Store Connect' → 'In-app purchase'. Test with a sandbox tester before submitting.")
end

# --- Submit
step.("ios-submit", "ios", "Submit the iOS version for App Review", confirm: true) do
  b = ask("  Build number to submit (Enter = latest processed build): ")
  sh(lane_env.merge("SUBMIT_BUILD_NUMBER" => b.empty? ? "latest" : b), "fastlane ios submit_review")
  puts "  Submitted. Release is manual: press 'Release this version' in App Store Connect after approval."
end
step.("android-golive", "android", "Send the Play release for review",
      manual: "#{sheet} → 'Google Play Console' → 6. Pressing 'Send changes for review' is yours.")

todo = steps.select { |st| st[:platform] == "both" || platforms.include?(st[:platform]) }
puts "\nFirst submission: #{a["name"]} (#{platforms.join(" + ")})  ·  #{(todo.map { |t| t[:id] } & done).size}/#{todo.size} steps done"
puts "Answers for the manual steps: #{File.join(app_dir, sheet)}\n"

todo.each_with_index do |st, i|
  next if done.include?(st[:id])
  puts "\n[#{i + 1}/#{todo.size}] #{st[:platform].upcase} · #{st[:title]}"
  if st[:manual]
    puts "  YOU: #{st[:manual]}"
    reply = ask("  Done? [Enter = done, s = skip for now, q = quit] ")
  elsif st[:confirm]
    reply = ask("  This publishes something. Type yes to run it, s to skip, q to quit: ")
    reply = "" if reply == "yes"
    reply = "q" unless ["", "s", "q"].include?(reply)
  else
    reply = ask("  Run it? [Enter = run, s = skip for now, q = quit] ")
  end
  exit 0 if reply == "q"
  next if reply == "s"
  begin
    st[:run]&.call
  rescue => e
    abort "\nSTOPPED at '#{st[:title]}': #{e.message}. Fix it and run the same command again; finished steps are skipped."
  end
  File.open(state_file, "a") { |f| f.puts st[:id] }
  done << st[:id]
end

left = todo.reject { |t| done.include?(t[:id]) }
puts left.empty? ? "\nAll steps done. Later releases: push a tag; listing changes: edit store.yml, run store-kit.rb, then the upload_metadata lanes." \
                 : "\n#{left.size} step(s) skipped. Run this again to finish them: #{left.map { |t| t[:id] }.join(", ")}"
