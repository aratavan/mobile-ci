#!/usr/bin/env ruby
# Checks <app>/store/store.yml and turns it into everything both stores need:
#   fastlane/metadata/<apple-locale>/*.txt, review_information/, copyright, categories  (deliver)
#   fastlane/screenshots/<apple-locale>/                                                (deliver)
#   fastlane/app_rating.json                                                            (deliver age rating)
#   fastlane/metadata/android/<play-locale>/ + images/                                  (supply)
#   ios/Runner/Info.plist ITSAppUsesNonExemptEncryption                                (export compliance)
#   store/SUBMIT.md  -> the answers for every console step no API can do
# Usage: ruby scripts/store-kit.rb <app-dir>
# Inputs besides store.yml (PNG only):
#   store/screenshots/iphone/*.png    1-10, 6.9" (1320x2868, 1290x2796, 1260x2736) or 6.5" (1284x2778, 1242x2688)
#   store/screenshots/ipad/*.png      1-10, 13" (2064x2752 or 2048x2732), only if app.ipad
#   store/screenshots/android/*.png   2-8 phone screenshots, sides 320-3840 px, long side <= 2x short side
#   store/graphics/play-icon.png      512x512 PNG with alpha
#   store/graphics/feature-graphic.png 1024x500
require "yaml"
require "json"
require "fileutils"
require "date"

module StoreKit
  module_function

  LEVEL = { "none" => "NONE", "mild" => "INFREQUENT_OR_MILD", "frequent" => "FREQUENT_OR_INTENSE" }.freeze
  APPLE_RATING = {  # store.yml content key -> Apple age rating key
    "violence_cartoon" => "violenceCartoonOrFantasy", "violence_realistic" => "violenceRealistic",
    "violence_graphic" => "violenceRealisticProlongedGraphicOrSadistic", "guns_or_weapons" => "gunsOrOtherWeapons",
    "sexual_content" => "sexualContentOrNudity", "sexual_content_graphic" => "sexualContentGraphicAndNudity",
    "profanity" => "profanityOrCrudeHumor", "horror" => "horrorOrFearThemes", "mature_themes" => "matureOrSuggestiveThemes",
    "drugs_alcohol_tobacco" => "alcoholTobaccoOrDrugUseOrReferences", "medical_info" => "medicalOrTreatmentInformation",
    "simulated_gambling" => "gamblingSimulated", "contests" => "contests"
  }.freeze
  APPLE_BOOL = {
    "ads" => "advertising", "gambling" => "gambling", "unrestricted_web_access" => "unrestrictedWebAccess",
    "user_generated_content" => "userGeneratedContent", "messaging_and_chat" => "messagingAndChat",
    "health_or_wellness_topics" => "healthOrWellnessTopics"
  }.freeze

  # type -> [Apple App Privacy "Category > Type", Play Data safety "Category > Type"]
  DATA_TYPES = {
    "name" => ["Contact Info > Name", "Personal info > Name"],
    "email" => ["Contact Info > Email Address", "Personal info > Email address"],
    "phone" => ["Contact Info > Phone Number", "Personal info > Phone number"],
    "address" => ["Contact Info > Physical Address", "Personal info > Address"],
    "user_id" => ["Identifiers > User ID", "Personal info > User IDs"],
    "device_id" => ["Identifiers > Device ID", "Device or other IDs > Device or other IDs"],
    "purchase_history" => ["Purchases > Purchase History", "Financial info > Purchase history"],
    "payment_info" => ["Financial Info > Payment Info", "Financial info > User payment info"],
    "precise_location" => ["Location > Precise Location", "Location > Precise location"],
    "coarse_location" => ["Location > Coarse Location", "Location > Approximate location"],
    "contacts" => ["Contacts > Contacts", "Contacts > Contacts"],
    "photos" => ["User Content > Photos or Videos", "Photos and videos > Photos"],
    "videos" => ["User Content > Photos or Videos", "Photos and videos > Videos"],
    "audio" => ["User Content > Audio Data", "Audio files > Voice or sound recordings"],
    "files" => ["User Content > Other User Content", "Files and docs > Files and docs"],
    "health" => ["Health & Fitness > Health", "Health and fitness > Health info"],
    "fitness" => ["Health & Fitness > Fitness", "Health and fitness > Fitness info"],
    "messages" => ["User Content > Emails or Text Messages", "Messages > Other in-app messages"],
    "user_content" => ["User Content > Other User Content", "App activity > Other user-generated content"],
    "search_history" => ["Search History > Search History", "App activity > In-app search history"],
    "product_interaction" => ["Usage Data > Product Interaction", "App activity > App interactions"],
    "crash_logs" => ["Diagnostics > Crash Data", "App info and performance > Crash logs"],
    "performance" => ["Diagnostics > Performance Data", "App info and performance > Diagnostics"],
    "advertising_data" => ["Usage Data > Advertising Data", "Device or other IDs > Device or other IDs"],
    "other" => ["Other Data > Other Data Types", "Personal info > Other info"]
  }.freeze
  PURPOSES = {  # -> [Apple, Play]
    "app_functionality" => ["App Functionality", "App functionality"],
    "analytics" => ["Analytics", "Analytics"],
    "personalization" => ["Product Personalization", "Personalization"],
    "advertising" => ["Third-Party Advertising", "Advertising or marketing"],
    "marketing" => ["Developer's Advertising or Marketing", "Advertising or marketing"],
    "account_management" => ["App Functionality", "Account management"],
    "fraud_prevention" => ["App Functionality", "Fraud prevention, security, and compliance"],
    "developer_communications" => ["App Functionality", "Developer communications"]
  }.freeze
  IPHONE_SIZES = [[1320, 2868], [1290, 2796], [1260, 2736], [1284, 2778], [1242, 2688]].freeze
  IPAD_SIZES = [[2064, 2752], [2048, 2732]].freeze
  AUDIENCES = %w[5- 6-8 9-12 13-15 16-17 18+].freeze
  EU = %w[AUT BEL BGR HRV CYP CZE DNK EST FIN FRA DEU GRC HUN IRL ITA LVA LTU LUX MLT NLD POL PRT ROU SVK SVN ESP SWE].freeze

  def load(app_dir)
    path = File.join(app_dir, "store", "store.yml")
    abort "STOP  #{path} not found. Phase 1 of the PRD workflow writes it; by hand, copy skills/design/prd-prototype/store.yml from aratavan/sbma." unless File.file?(path)
    YAML.safe_load(File.read(path)) || {}
  end

  def ios?(s)
    Array(s.dig("app", "platforms")).include?("ios")
  end

  def android?(s)
    Array(s.dig("app", "platforms")).include?("android")
  end

  # PNG width, height, has-alpha from the IHDR chunk. nil if not a PNG.
  def png_info(file)
    head = File.binread(file, 26)
    return nil unless head&.start_with?("\x89PNG".b)
    w, h = head[16, 8].unpack("NN")
    [w, h, [4, 6].include?(head.getbyte(25))]
  end

  def pngs(app_dir, sub)
    Dir[File.join(app_dir, "store", sub, "*")].select { |f| File.file?(f) && !File.basename(f).start_with?(".") }.sort
  end

  def check(app_dir, s)
    errors = []
    need = ->(key, label = key) { errors << "#{label} is empty" if s.dig(*key.split(".")).to_s.strip.empty? }
    max = ->(key, n) { v = s.dig(*key.split(".")).to_s; errors << "#{key} is #{v.length} chars (max #{n})" if v.length > n }
    url = ->(key) { v = s.dig(*key.split(".")).to_s; errors << "#{key} must start with https://" unless v.empty? || v.start_with?("https://") }

    plats = Array(s.dig("app", "platforms"))
    errors << "app.platforms must list ios and/or android" if plats.empty? || !(plats - %w[ios android]).empty?
    %w[app.name app.bundle_id app.short_name app.repo app.version app.copyright listing.description
       listing.support_url listing.privacy_url listing.contact_email].each { |k| need.(k) }
    errors << "replace every CHANGE_ME in store.yml" if File.read(File.join(app_dir, "store", "store.yml")).include?("CHANGE_ME")
    errors << "app.bundle_id must look like com.aratavan.myapp" unless s.dig("app", "bundle_id").to_s.match?(/\A[a-z][a-z0-9]*(\.[a-z][a-z0-9_]*)+\z/)
    errors << "app.version must look like 1.0.0" unless s.dig("app", "version").to_s.match?(/\A\d+\.\d+\.\d+\z/)
    max.("app.name", 30)
    max.("listing.description", 4000)
    max.("listing.whats_new", 4000)
    %w[listing.support_url listing.privacy_url listing.marketing_url listing.website security.deletion_url].each { |k| url.(k) }

    if ios?(s)
      %w[listing.subtitle listing.keywords listing.apple_category review.first_name review.last_name review.phone review.email].each { |k| need.(k) }
      max.("listing.subtitle", 30)
      max.("listing.promotional_text", 170)
      kw = s.dig("listing", "keywords").to_s
      errors << "listing.keywords is #{kw.bytesize} bytes (max 100)" if kw.bytesize > 100
      errors << "listing.keywords: no space after commas (it wastes characters)" if kw.include?(", ")
      errors << "review.phone needs a country code, e.g. +91 ..." unless s.dig("review", "phone").to_s.start_with?("+")
      errors << "locales.apple is empty" if s.dig("locales", "apple").to_s.empty?
    end
    if android?(s)
      %w[listing.short_description listing.play_category locales.play].each { |k| need.(k) }
      max.("listing.short_description", 80)
      errors << "listing.play_app_or_game must be app or game" unless %w[app game].include?(s.dig("listing", "play_app_or_game"))
      errors << "play.account_type must be organization or personal" unless %w[organization personal].include?(s.dig("play", "account_type"))
    end

    if s.dig("review", "login_required")
      need.("review.demo_user")
      need.("review.notes", "review.notes (tell the reviewer how to sign in and what to try)")
      errors << "login_required: set security.deletion_url (Play asks for a web link to delete an account)" if android?(s) && s.dig("security", "deletion_url").to_s.empty?
    end
    if pro?(s)
      %w[pro.product_id pro.name pro.description].each { |k| need.(k) }
      max.("pro.name", 30)
      max.("pro.description", 45)
      errors << "pro.product_id: lowercase letters, digits, _ and . only, e.g. com.aratavan.myapp.pro" unless s.dig("pro", "product_id").to_s.match?(/\A[a-z0-9][a-z0-9_.]*\z/)
      errors << "pro.price_inr must be a whole number of rupees, e.g. 199" unless s.dig("pro", "price_inr").to_s.match?(/\A\d+\z/)
      errors << "pro.price_usd must look like 2.99" unless s.dig("pro", "price_usd").to_s.match?(/\A\d+\.\d{2}\z/)
      errors << "content.digital_purchases must be true when pro.enabled (both stores ask)" unless s.dig("content", "digital_purchases") == true
      errors << "review.notes must say where the Pro purchase screen is" if s.dig("review", "notes").to_s.strip.empty?
      if ios?(s) && !(File.file?(f = File.join(app_dir, "store", "graphics", "pro-review.png")) && png_info(f))
        errors << "store/graphics/pro-review.png missing (PNG screenshot of the Pro purchase screen, for Apple review)"
      end
    end
    countries = Array(s.dig("pricing", "countries"))
    errors << "pricing.countries must be [ALL] or three-letter IDs like IND" unless countries == ["ALL"] || (!countries.empty? && countries.all? { |c| c.to_s.match?(/\A[A-Z]{3}\z/) })

    Array(s["data_collected"]).each_with_index do |d, i|
      errors << "data_collected[#{i}].type '#{d["type"]}' unknown (see the list in store.yml)" unless DATA_TYPES.key?(d["type"])
      p = Array(d["purposes"])
      errors << "data_collected[#{i}] needs at least one purpose" if p.empty?
      (p - PURPOSES.keys).each { |x| errors << "data_collected[#{i}] purpose '#{x}' unknown" }
    end
    errors << "security.deletion must be in_app, web_request or none" unless %w[in_app web_request none].include?(s.dig("security", "deletion"))

    c = s["content"] || {}
    APPLE_RATING.each_key { |k| errors << "content.#{k} must be none, mild or frequent" unless LEVEL.key?(c[k].to_s) }
    (Array(c["audience"]).map(&:to_s) - AUDIENCES).each { |a| errors << "content.audience '#{a}' unknown (use #{AUDIENCES.join(' ')})" }
    errors << "content.audience is empty" if Array(c["audience"]).empty?
    if c["kids_category"] && !%w[FIVE_AND_UNDER SIX_TO_EIGHT NINE_TO_ELEVEN].include?(c["kids_age_band"])
      errors << "content.kids_age_band must be FIVE_AND_UNDER, SIX_TO_EIGHT or NINE_TO_ELEVEN when kids_category is true"
    end

    errors.concat(check_images(app_dir, s))
    errors
  end

  def check_images(app_dir, s)
    errors = []
    shots = lambda do |sub, range, label, &ok|
      files = pngs(app_dir, sub)
      errors << "store/#{sub}: #{files.size} files, need #{range.min}-#{range.max} (#{label})" unless range.cover?(files.size)
      files.each do |f|
        info = png_info(f)
        next errors << "#{f}: not a PNG" unless info
        errors << "#{f}: #{info[0]}x#{info[1]} is not a valid #{label} size" unless ok.(info[0], info[1])
      end
    end
    if ios?(s)
      shots.("screenshots/iphone", 1..10, "iPhone 6.9\" or 6.5\"") { |w, h| IPHONE_SIZES.include?([w, h]) || IPHONE_SIZES.include?([h, w]) }
      shots.("screenshots/ipad", 1..10, "iPad 13\"") { |w, h| IPAD_SIZES.include?([w, h]) || IPAD_SIZES.include?([h, w]) } if s.dig("app", "ipad")
    end
    if android?(s)
      shots.("screenshots/android", 2..8, "Play phone") { |w, h| [w, h].min >= 320 && [w, h].max <= 3840 && [w, h].max <= 2 * [w, h].min }
      { "play-icon.png" => [512, 512, true], "feature-graphic.png" => [1024, 500, false] }.each do |name, (w, h, alpha)|
        f = File.join(app_dir, "store", "graphics", name)
        info = File.file?(f) && png_info(f)
        if !info then errors << "store/graphics/#{name} missing (PNG #{w}x#{h})"
        elsif info[0, 2] != [w, h] then errors << "store/graphics/#{name} is #{info[0]}x#{info[1]}, must be #{w}x#{h}"
        elsif alpha && !info[2] then errors << "store/graphics/#{name} must be a 32-bit PNG with alpha"
        end
      end
    end
    errors
  end

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text.to_s.strip + "\n")
  end

  def copy_dir(files, dest)
    FileUtils.rm_rf(dest)
    FileUtils.mkdir_p(dest)
    files.each_with_index { |f, i| FileUtils.cp(f, File.join(dest, format("%02d_%s", i + 1, File.basename(f)))) }
  end

  def generate(app_dir, s)
    fl = File.join(app_dir, "fastlane")
    l = s["listing"]
    if ios?(s)
      meta = File.join(fl, "metadata")
      loc = File.join(meta, s.dig("locales", "apple"))
      { "name" => s.dig("app", "name"), "subtitle" => l["subtitle"], "description" => l["description"],
        "keywords" => l["keywords"], "promotional_text" => l["promotional_text"], "release_notes" => l["whats_new"],
        "support_url" => l["support_url"], "marketing_url" => l["marketing_url"], "privacy_url" => l["privacy_url"] }.each do |k, v|
        v.to_s.strip.empty? ? FileUtils.rm_f(File.join(loc, "#{k}.txt")) : write(File.join(loc, "#{k}.txt"), v)
      end
      write(File.join(meta, "copyright.txt"), s.dig("app", "copyright"))
      write(File.join(meta, "primary_category.txt"), l["apple_category"])
      sec = l["apple_secondary_category"].to_s
      sec.empty? ? FileUtils.rm_f(File.join(meta, "secondary_category.txt")) : write(File.join(meta, "secondary_category.txt"), sec)
      r = s["review"]
      rev = File.join(meta, "review_information")
      { "first_name" => r["first_name"], "last_name" => r["last_name"], "phone_number" => r["phone"],
        "email_address" => r["email"], "notes" => r["notes"], "demo_user" => (r["login_required"] ? r["demo_user"] : "") }.each do |k, v|
        v.to_s.strip.empty? ? FileUtils.rm_f(File.join(rev, "#{k}.txt")) : write(File.join(rev, "#{k}.txt"), v)
      end
      copy_dir(pngs(app_dir, "screenshots/iphone") + (s.dig("app", "ipad") ? pngs(app_dir, "screenshots/ipad") : []),
               File.join(fl, "screenshots", s.dig("locales", "apple")))
      write(File.join(fl, "app_rating.json"), JSON.pretty_generate(apple_rating(s)))
      set_encryption_flag(app_dir, s)
    end
    if android?(s)
      loc = File.join(fl, "metadata", "android", s.dig("locales", "play"))
      write(File.join(loc, "title.txt"), s.dig("app", "name"))
      write(File.join(loc, "short_description.txt"), l["short_description"])
      write(File.join(loc, "full_description.txt"), l["description"])
      cl = File.join(loc, "changelogs", "default.txt")
      l["whats_new"].to_s.strip.empty? ? FileUtils.rm_f(cl) : write(cl, l["whats_new"])
      img = File.join(loc, "images")
      FileUtils.mkdir_p(img)
      FileUtils.cp(File.join(app_dir, "store", "graphics", "play-icon.png"), File.join(img, "icon.png"))
      FileUtils.cp(File.join(app_dir, "store", "graphics", "feature-graphic.png"), File.join(img, "featureGraphic.png"))
      copy_dir(pngs(app_dir, "screenshots/android"), File.join(img, "phoneScreenshots"))
    end
    write(File.join(app_dir, "store", "SUBMIT.md"), submit_sheet(s))
  end

  def apple_rating(s)
    c = s["content"]
    out = APPLE_RATING.to_h { |k, apple| [apple, LEVEL[c[k].to_s]] }
    APPLE_BOOL.each { |k, apple| out[apple] = c[k] == true }
    out.merge!("lootBox" => false, "parentalControls" => false, "ageAssurance" => false)
    out["kidsAgeBand"] = c["kids_age_band"] if c["kids_category"]
    out
  end

  def set_encryption_flag(app_dir, s)
    plist = File.join(app_dir, "ios", "Runner", "Info.plist")
    return warn("WARN  #{plist} not found; set ITSAppUsesNonExemptEncryption yourself") unless File.file?(plist)
    value = s.dig("security", "uses_non_exempt_encryption") ? "true" : "false"
    pb = "/usr/libexec/PlistBuddy"
    system(pb, "-c", "Set :ITSAppUsesNonExemptEncryption #{value}", plist, err: File::NULL) ||
      system(pb, "-c", "Add :ITSAppUsesNonExemptEncryption bool #{value}", plist) ||
      abort("STOP  could not write ITSAppUsesNonExemptEncryption to #{plist}")
  end

  def pro?(s)
    s.dig("pro", "enabled") == true
  end

  def yn(v)
    v ? "Yes" : "No"
  end

  def submit_sheet(s)
    a, l, c, sec, r = s["app"], s["listing"], s["content"], s["security"], s["review"]
    data = Array(s["data_collected"])
    countries = Array(s.dig("pricing", "countries"))
    pro = s["pro"] || {}
    inr, usd = pro["price_inr"], pro["price_usd"]
    o = []
    o << "# #{a["name"]}: store submission sheet"
    o << ""
    o << "Generated by `mobile-ci/scripts/store-kit.rb` from `store/store.yml` on #{Date.today}. Don't edit: change store.yml and run it again."
    o << "Everything else is uploaded by `first-submit.rb`. These are the console steps no API can do; copy each answer as written."

    if ios?(s)
      o << "" << "## App Store Connect"
      o << "" << "### App Privacy (App Store Connect → your app → App Privacy)"
      o << "- Privacy Policy URL: #{l["privacy_url"]}"
      o << "- Do you or your third-party partners collect data from this app? **#{yn(!data.empty?)}**"
      data.group_by { |d| DATA_TYPES[d["type"]][0] }.each do |label, ds|
        purposes = ds.flat_map { |d| d["purposes"] }.map { |p| PURPOSES[p][0] }.uniq
        o << "- **#{label}**"
        o << "  - Purposes: #{purposes.join(", ")}"
        o << "  - Linked to the user's identity: #{yn(ds.any? { |d| d["linked_to_user"] })}"
        o << "  - Used for tracking: #{yn(ds.any? { |d| d["tracking"] })}"
      end
      o << "- Then press **Publish** on the App Privacy page."
      o << "" << "### Pricing and Availability"
      o << "- Set by the script: free#{countries == ["ALL"] ? "" : ", available in #{countries.join(", ")}"}."
      o << "- Countries: #{countries == ["ALL"] ? "set by hand → Availability → all countries or regions" : "check them on the page"}."
      if pro?(s)
        o << "" << "### In-app purchase: #{pro["name"]} (Monetization → In-App Purchases → +)"
        o << "- Once per account first: Business → **Paid Apps Agreement** signed, with bank and tax forms done. Without it purchases fail."
        o << "- Type: **Non-Consumable**. Reference name: #{a["name"]} #{pro["name"]}. Product ID: `#{pro["product_id"]}`"
        o << "- Availability: #{countries == ["ALL"] ? "all countries" : countries.join(", ")}."
        o << "- Price Schedule → base country **United States → US$#{usd}** (converted for every other country), then **Add Pricing → India → ₹#{inr}**."
        o << "- App Store Localization (#{s.dig("locales", "apple")}): display name `#{pro["name"]}`, description `#{pro["description"]}`."
        o << "- Review Information: screenshot `store/graphics/pro-review.png`; notes: #{s.dig("review", "notes")}"
        o << "- **Before you submit the app:** open the version page → **In-App Purchases and Subscriptions** → select #{pro["name"]}. The first purchase is only reviewed together with an app version."
        o << "- Testing: Users and Access → Sandbox → add a sandbox tester, sign in with it on the phone under Settings → Developer, buy Pro, delete and reinstall the app, tap Restore."
      end
      if countries == ["ALL"] || !(countries & EU).empty?
        o << "- EU: App Store Connect → Business → **Digital Services Act**: declare trader status (Aratavan is a trader if it earns money from apps)."
      end
      o << "" << "### Answered by the script (check only)"
      o << "- Export compliance: Info.plist `ITSAppUsesNonExemptEncryption = #{sec["uses_non_exempt_encryption"] ? "true" : "false"}`#{sec["uses_non_exempt_encryption"] ? " → you must also upload export documentation in App Store Connect" : ""}."
      o << "- Age rating: from `fastlane/app_rating.json`."
      o << "- Content rights: contains third-party content = #{yn(c["third_party_content"])}."
      o << "- Sign-in required: #{yn(r["login_required"])}#{r["login_required"] ? " (demo user #{r["demo_user"]}; password from STORE_DEMO_PASSWORD)" : ""}."
    end

    if android?(s)
      o << "" << "## Google Play Console"
      o << "" << "### 1. Create app (Home → Create app)"
      o << "- App name: #{a["name"]}"
      o << "- Default language: #{s.dig("locales", "play")}"
      o << "- App or game: #{l["play_app_or_game"].capitalize}"
      o << "- Free or paid: Free"
      o << "- Tick the Developer Program Policies and US export laws declarations."
      o << "" << "### 2. First upload (Test and release → Testing → Internal testing)"
      o << "- Testers: create an email list with: #{Array(s.dig("play", "testers")).join(", ").then { |t| t.empty? ? "(add testers to play.testers in store.yml)" : t }}"
      o << "- Create new release → Play App Signing: use the Google-generated key → upload the AAB that first-submit.rb built."
      o << "- Release name: #{a["version"]} (1). Release notes: #{l["whats_new"].to_s.strip.empty? ? "First release." : l["whats_new"].strip}"
      o << "- Save → Review release → **Start rollout to Internal testing**."
      o << "" << "### 3. App content (Policy and programs → App content)"
      o << "- **Privacy policy:** #{l["privacy_url"]}"
      o << "- **App access:** #{r["login_required"] ? "All or some functionality is restricted → add instructions: user `#{r["demo_user"]}`, the password from STORE_DEMO_PASSWORD. Notes: #{r["notes"]}" : "All functionality is available without special access"}"
      o << "- **Ads:** #{c["ads"] ? "Yes, my app contains ads" : "No, my app does not contain ads"}"
      o << "- **Content rating** (questionnaire): email #{l["contact_email"]}, category #{l["play_app_or_game"] == "game" ? "Game" : "All other app types"}. Answers:"
      o << "  - Violence: cartoon #{c["violence_cartoon"]}, realistic #{c["violence_realistic"]}, graphic #{c["violence_graphic"]}, weapons #{c["guns_or_weapons"]}"
      o << "  - Sexuality: #{c["sexual_content"]}, graphic #{c["sexual_content_graphic"]}"
      o << "  - Language (profanity, crude humour): #{c["profanity"]}"
      o << "  - Controlled substances (drugs, alcohol, tobacco): #{c["drugs_alcohol_tobacco"]}"
      o << "  - Fear / horror: #{c["horror"]}; mature themes: #{c["mature_themes"]}"
      o << "  - Gambling: real money #{yn(c["gambling"])}, simulated #{c["simulated_gambling"]}"
      o << "  - Users can interact or exchange content: #{yn(c["messaging_and_chat"] || c["user_generated_content"])}"
      o << "  - Shares the user's location with other users: #{yn(c["shares_location"])}"
      o << "  - Digital purchases: #{yn(c["digital_purchases"])}"
      o << "  - Unrestricted internet access (web browser): #{yn(c["unrestricted_web_access"])}"
      o << "  - Anything 'none' above = answer No."
      o << "- **Target audience:** #{Array(c["audience"]).join(", ")}#{c["kids_category"] ? " (Families policy applies: also complete the Families section)" : ""}"
      o << "- **News app:** #{yn(s.dig("declarations", "news_app"))}"
      o << "- **Data safety:**"
      o << "  - Does your app collect or share any of the required user data types? **#{yn(!data.empty?)}**"
      unless data.empty?
        o << "  - Is all of the user data encrypted in transit? #{yn(sec["encrypted_in_transit"])}"
        o << "  - Account creation / deletion: #{{ "in_app" => "people can delete their data in the app", "web_request" => "people request deletion at #{sec["deletion_url"]}", "none" => "no deletion (nothing stored)" }[sec["deletion"]]}#{sec["deletion_url"].to_s.empty? ? "" : "; deletion link: #{sec["deletion_url"]}"}"
        data.each do |d|
          o << "  - **#{DATA_TYPES[d["type"]][1]}**: collected Yes, shared #{yn(d["shared"])}, processed ephemerally #{yn(d["ephemeral"])}, #{d["optional"] ? "optional" : "required"}; purposes: #{d["purposes"].map { |p| PURPOSES[p][1] }.uniq.join(", ")}"
        end
      end
      o << "- **Government apps:** #{yn(s.dig("declarations", "government_app"))}"
      o << "- **Financial features:** #{s.dig("declarations", "financial_features") ? "declare the features you offer" : "My app doesn't provide any financial features"}"
      o << "- **Health apps:** #{s.dig("declarations", "health_app") ? "declare the health features" : "My app does not have any health features"}"
      o << "" << "### 4. Store settings (Grow users → Store presence → Store settings)"
      o << "- Category: #{l["play_category"]}"
      o << "- Contact email: #{l["contact_email"]}#{l["contact_phone"].to_s.empty? ? "" : ", phone #{l["contact_phone"]}"}#{l["website"].to_s.empty? ? "" : ", website #{l["website"]}"}"
      o << "- Listing text, icon, feature graphic and screenshots are uploaded by the script."
      if pro?(s)
        o << "" << "### 4b. In-app product: #{pro["name"]} (Monetize with Play → Products → One-time products → Create)"
        o << "- Once per account first: Setup → **Payments profile**. Without it you can't create products."
        o << "- Play only allows products after it has seen a build with Play Billing. The internal-testing AAB from step 2 must already include the Pro purchase code."
        o << "- Product ID: `#{pro["product_id"]}` · Name: `#{pro["name"]}` · Description: `#{pro["description"]}`"
        o << "- Purchase option: Buy. Price: default **US$#{usd}** (converted for every country), then edit **India → ₹#{inr}**. Save → **Activate**."
        o << "- Testing: Setup → **License testing** → add the testers' Google accounts. They can buy without being charged."
      end
      o << "" << "### 5. Countries (Test and release → Production → Countries/regions)"
      o << "- #{countries == ["ALL"] ? "Add all countries" : countries.join(", ")}"
      o << "" << "### 6. Go live"
      if s.dig("play", "account_type") == "personal"
        o << "- Personal account: run a **closed test** first (Play currently asks for at least 12 testers opted in for 14 days; check the number shown in your console). Then apply for production access on the Dashboard."
      end
      o << "- Production → Create new release → add the build from the library → Next → Save."
      o << "- Publishing overview → **Send changes for review**. This is the publish button: press it yourself."
    end
    o.join("\n")
  end

  def run(app_dir)
    s = load(app_dir)
    errors = check(app_dir, s)
    unless errors.empty?
      warn "store.yml / store assets need fixing:"
      errors.each { |e| warn "  - #{e}" }
      exit 1
    end
    generate(app_dir, s)
    puts "OK  wrote fastlane/ metadata, screenshots and store/SUBMIT.md in #{app_dir}"
    s
  end
end

if $PROGRAM_NAME == __FILE__
  app_dir = File.expand_path(ARGV[0] || abort("Usage: ruby store-kit.rb <app-dir>"))
  StoreKit.run(app_dir)
end
