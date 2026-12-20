# Aratavan mobile-ci

One shared pipeline that builds every Aratavan Flutter app on our own Mac and ships it to testers:

- **Android** → signed AAB → Google Play **Internal testing**
- **iOS** → signed IPA → **TestFlight** (internal testers)
- A copy of every AAB / APK / IPA stays on the Mac in `~/aratavan-builds/<repo>/<version>/`

**Cost:** ₹0 in CI. GitHub doesn't charge minutes for a self-hosted runner. The only fees are the Apple Developer Program (US$99/year) and the one-time Google Play fee you've already paid.

**To release an app:** `git tag v1.2.0 && git push origin v1.2.0`. That's all.

> The GitHub organization slug is **`aratavan`** (used in `templates/release.yml`, the workflow's `ci_repository` default, `scripts/push-secrets.sh` and `scripts/shared.env.example`).

---

## How it fits together

```
App repo (private)                    mobile-ci (PUBLIC, no secrets)          Your Intel MacBook Pro
.github/workflows/release.yml  ──►    .github/workflows/flutter-release.yml ─► runner "aratavan-mac"
   (15 lines, sets bundle_id)          fastlane/Fastfile                        Flutter, Xcode 26, fastlane
                                       scripts/*                               ├─► Play internal testing
                                                                               └─► TestFlight
ios-certificates (PRIVATE) ◄── fastlane match (encrypted certificates and profiles)
```

Why `mobile-ci` is **public**: it holds no secrets, and making it public lets every private app repo call the shared workflow and check it out without extra tokens. All secrets live in each app repo's settings.

Why secrets are **per repo**: GitHub Free organizations can't share organization-level secrets with private repos. `scripts/push-secrets.sh` copies them into each repo with one command.

---

## Part A: One-time setup (about half a day)

### 1. Accounts
- [x] **Apple Developer Program as an Organization** (needs a D-U-N-S number for Aratavan; allow 1–2 weeks). Then invite both teammates in App Store Connect → Users and Access.
- [ ] **App Store Connect API key:** Users and Access → Integrations → App Store Connect API → Team Keys → create one with the **App Manager** role. Note the **Key ID** and **Issuer ID**, and download the `.p8` file (you can only download it once).
- [ ] **Apple Team ID:** developer.apple.com → Account → Membership details.
- [ ] **Google Play service account:** in Google Cloud, create a service account, enable the *Google Play Android Developer API*, and create a JSON key. In Play Console → Users and permissions, invite the service account's email with permission to release to testing tracks for all apps.

### 2. GitHub
- [ ] Create **`aratavan/mobile-ci`** as a **public** repo and push this folder to it.
- [ ] Create **`aratavan/ios-certificates`** as an empty **private** repo.
- [ ] Create a fine-grained personal access token with resource owner **aratavan**, access only to `ios-certificates`, and **Contents: Read-only** permission. CI uses it to read the certificates.
- [ ] Settings → Actions → Runners → Runner groups → Default: make sure **"Allow public repositories" is off**.

### 3. The Mac (admin account)
- [ ] Install **Xcode 26** from the App Store, then:
  ```bash
  sudo xcode-select -s /Applications/Xcode.app
  sudo xcodebuild -license accept
  sudo xcodebuild -runFirstLaunch
  ```
- [ ] `brew install fastlane cocoapods gh openjdk@17 && brew install --cask android-commandlinetools`
- [ ] Create a **separate standard macOS user** called `cibuild` (System Settings → Users & Groups).
  *Why:* anyone who can push to an app repo can run code on this Mac. A separate user keeps your personal files, browser sessions and keychain out of reach.
- [ ] Energy settings: turn on **"Prevent automatic sleeping when the display is off"** while on power. Keep the Mac on a stand or cooling pad, because the 2019 i9 slows down when it gets hot.

### 4. The Mac (`cibuild` account)
- [ ] Log in as `cibuild` and run `bash scripts/setup-mac.sh`. It checks Xcode and the tools, installs Flutter and the Android SDK, and runs `flutter doctor`.
- [ ] Register the runner: GitHub → **aratavan org** → Settings → Actions → Runners → **New self-hosted runner** → macOS **x64**. Run the download and `config.sh` commands it shows, adding:
  ```bash
  ./config.sh --url https://github.com/aratavan --token <TOKEN> --labels aratavan-mac --unattended
  ```
- [ ] Run `bash scripts/setup-mac.sh ~/actions-runner` again. This writes the runner's `.env` and `.path` files.
- [ ] Install the runner as a service: `cd ~/actions-runner && ./svc.sh install && ./svc.sh start`
- [ ] Switch back to your own account with **fast user switching**, without logging `cibuild` out, so the runner keeps working in the background.

### 5. Your secrets file (your own account)
- [ ] `mkdir -p ~/.aratavan-ci && chmod 700 ~/.aratavan-ci`
- [ ] Copy `scripts/shared.env.example` to `~/.aratavan-ci/shared.env`, fill it in, and run `chmod 600` on it. Put the `.p8` file and the Play JSON key in the same folder.
- [ ] `gh auth login` as an org owner.
- [ ] **Back up `~/.aratavan-ci`** to an encrypted drive or password manager. It holds every signing key.

---

## Part B: Adding a new app (about 20 minutes)

> For a first store submission, do steps 1–2 here, then use **Part C**, which runs steps 3–9 for you.

Replace `myapp` with the app's short name.

1. **Set the IDs** to `com.aratavan.myapp`:
   - Android: `applicationId` in `android/app/build.gradle.kts`
   - iOS: the bundle identifier of the Runner target. CI also enforces it at build time.
2. **Add release signing** to `android/app/build.gradle.kts` (the standard Flutter pattern; CI writes `android/key.properties` at build time):
   ```kotlin
   import java.io.FileInputStream
   import java.util.Properties

   val keystoreProperties = Properties()
   val keystorePropertiesFile = rootProject.file("key.properties")
   if (keystorePropertiesFile.exists()) {
       keystoreProperties.load(FileInputStream(keystorePropertiesFile))
   }

   android {
       // ...existing config...
       signingConfigs {
           create("release") {
               keyAlias = keystoreProperties["keyAlias"] as String?
               keyPassword = keystoreProperties["keyPassword"] as String?
               storeFile = keystoreProperties["storeFile"]?.let { file(it) }
               storePassword = keystoreProperties["storePassword"] as String?
           }
       }
       buildTypes {
           release {
               signingConfig = signingConfigs.getByName("release")
           }
       }
   }
   ```
   Check that `key.properties` is listed in `android/.gitignore` (the Flutter template already does this).
3. **Create the upload key:** `bash scripts/new-android-keystore.sh myapp`
4. **Play Console:** create the app, fill in the required setup items, and do the **first upload by hand**. Google doesn't allow the first upload through the API. Build it locally with `--build-number 1`, signed with the new key, and roll it out to Internal testing with your testers added.
5. **Apple:** register the bundle ID at developer.apple.com → Identifiers. Create the app in App Store Connect with that bundle ID. In TestFlight, create an internal testing group with automatic distribution turned on.
6. **iOS certificates (one-time):** from this folder, run `bash scripts/ios-certs-init.sh com.aratavan.myapp`. All apps share one distribution certificate; each app gets its own profile.
7. **Add the workflow:** copy `templates/release.yml` to the app repo as `.github/workflows/release.yml` and set `bundle_id`.
8. **Push the secrets:** `bash scripts/push-secrets.sh <repo-name> myapp`
9. **Release:** `git tag v1.0.0 && git push origin v1.0.0`, then watch the repo's **Actions** tab.

---

## Part C: First store submission (both stores, guided)

Parts B3–B9 and the store listing are done by one runner. It runs every step a script can do and stops at each console-only step with the exact answers to paste.

1. **Answers:** `<app>/store/store.yml`. Phase 1 of the PRD workflow (sbma `prd-prototype`) writes it by asking you. By hand: copy [`skills/design/prd-prototype/store.yml`](https://github.com/aratavan/sbma/blob/main/skills/design/prd-prototype/store.yml) from sbma. Never put a password in it.
2. **Images (PNG):**
   - `store/screenshots/iphone/`: 1–10 screenshots, 6.9″ (1320×2868) or 6.5″
   - `store/screenshots/ipad/`: only if `app.ipad: true`, 13″ (2064×2752)
   - `store/screenshots/android/`: 2–8 phone screenshots
   - `store/graphics/play-icon.png`: 512×512 with alpha
   - `store/graphics/feature-graphic.png`: 1024×500
   - `store/graphics/pro-review.png`: only if `pro.enabled`, a screenshot of the Pro purchase screen (Apple review)
3. **Check and generate:** `ruby scripts/store-kit.rb <app-dir>`. It lists everything missing or too long, then writes `fastlane/` (metadata, screenshots, age rating), sets the iOS encryption flag, and writes **`store/SUBMIT.md`**, the answer sheet for the console steps.
4. **Run:** `ruby scripts/first-submit.rb <app-dir>` (add `ios` or `android` to do one store; set `STORE_DEMO_PASSWORD=...` if reviewers need a login). Progress is saved in `store/.first-submit-done`, so after a failure, fix it and run the same command again.

| Step | Who | iOS | Android |
|---|---|---|---|
| Upload key | script | | ✓ |
| Create the app record | script (Apple ID sign-in + 2FA) / **you** on Play | ✓ | ✓ |
| First signed AAB, upload to internal testing | script builds, **you** upload | | ✓ |
| Bundle ID, certificates, TestFlight group | script / **you** (group) | ✓ | |
| Release workflow + secrets, tag v1.0.0 → CI builds both | script (asks `yes` before tagging) | ✓ | ✓ |
| Listing text, screenshots, icon, feature graphic | script | ✓ | ✓ |
| Age rating, review contact, free price, countries | script | ✓ | |
| Pro in-app purchase (₹199 India, US$2.99 elsewhere), agreements / payments profile, sandbox + license testers | **you**, steps in SUBMIT.md (fastlane can't create products) | ✓ | ✓ |
| App Privacy / Data safety, content rating, target audience, ads, app access, declarations | **you**, answers in SUBMIT.md | ✓ | ✓ |
| Submit for review | script after you type `yes` | ✓ | |
| Send changes for review | **you** | | ✓ |

After that, every update is: push a tag for a build; edit `store.yml`, run `store-kit.rb`, then `fastlane ios upload_metadata` / `fastlane android upload_metadata` for listing changes.

---

## Day-to-day

| You want to… | Do this |
|---|---|
| Send a build to testers | Push a tag `vX.Y.Z` (it must match `1.2.3` format) |
| Rebuild without a new tag | Actions tab → *Release to testers* → **Run workflow** (uses the version in `pubspec.yaml`) |
| Retry after a failure | **Re-run failed jobs**, not *all* jobs. Play rejects a build number it has already received. |
| Find an APK to share directly | On the Mac: `~/aratavan-builds/<repo>/<version>+<build>/` |
| Rotate a shared secret | Update `shared.env`, then re-run `push-secrets.sh` for each app repo |

Build numbers are the GitHub run number + 100, so they always go up and stay above the first manual upload.

## Troubleshooting

| Error | Fix |
|---|---|
| `Only releases with status draft may be created on draft app` | The Play app is still a draft. Finish step 4 of Part B, or temporarily set `play_release_status: draft` in the app's `release.yml` and roll the release out by hand. |
| `Version code X has already been used` | You re-ran all jobs. Push a new tag, or re-run only the failed iOS job. |
| `match did not return a profile` | Step 6 of Part B wasn't run for this bundle ID. |
| `No signing certificate "Apple Distribution" found` | Check that `CI_KEYCHAIN_PASSWORD` is the same value in every repo. To reset, delete `~/Library/Keychains/aratavan-ci.keychain-db` in the `cibuild` account and re-run. |
| Job stuck on "Waiting for a runner" | The Mac is asleep, or `cibuild` was logged out. Log `cibuild` in and run `./svc.sh status`. |
| App Store Connect rejects the SDK version | Xcode must be at least the version Apple currently requires (Xcode 26 since April 2026). Update Xcode. |

## Known limit: Intel Mac lifetime

macOS 26 Tahoe is the last macOS for Intel Macs. When Apple raises the minimum Xcode for uploads (usually each April), check that the new Xcode still runs on this Mac. If it doesn't, move the runner to an Apple Silicon Mac: install the same tools, register the runner with the same `aratavan-mac` label, and nothing else changes. Android builds aren't affected.
