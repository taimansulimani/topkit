---
description: Topkit is live on the Mac App Store; how a change goes local, TestFlight, then a store release with notes.
---

# Topkit — release flow (live app)

Topkit is live on the Mac App Store (`com.topkit.app`, Apple id 6761268614) since 27 Aug 2026, with paying users; 1.1 since 3 Dec 2026. Only Tommy is on TestFlight. The general rule is `apps-in-production` in agent-rules; this is the Topkit detail.

## Steps

1. **Local:** work on a branch (main is protected: PR plus both CI checks). Run the local build with `scripts/run-dev.sh`: it builds Debug and runs it as `/Applications/Topkit Dev.app`. Never hand him a build in `/tmp` or DerivedData: Settings only lists apps Launch Services can find by bundle id, which excludes those folders, so the permission prompt opens Settings with nothing to switch on. Debug and Release builds are **Topkit Dev** (`Topkit Dev.app`, `com.topkit.app.dev`, unsandboxed): their own entry in Privacy & Security, own settings and clipboard history, so testing never touches the store app's permissions. Only the `AppStore` config is `com.topkit.app`. Never give a local build the store id: macOS ties permissions to id plus signature, so the two builds keep revoking each other and "Quit & Reopen" launches the store copy. The file name matters as much as the id: Privacy & Security lists apps by file name, so a dev build named `Topkit.app` shows as a second "Topkit" and he flips the wrong switch. The "Check Bundle ID" build phase fails any build that breaks either.
2. **TestFlight:** `bundle exec fastlane fire message:"…"` on his word (see `topkit-fire-red-team`). It runs `upload_build` → `upload_to_testflight` only, never an App Store version. Report the build number and confirm it reached TestFlight via the API.
3. **Store release:** only on his explicit yes for that version. Before it: the version is the one local builds already carry, `release_notes.txt` rewritten, metadata checked (below). `release` submits for review with `automatic_release: false`; releasing after approval is another yes.
4. **Media check before every store release:** run the media check (`scripts/media-check*`, from TEC-369) against the version being released. Every screenshot or App Preview it reports out of date is **Required**: regenerate it and upload it (previews with `upload_app_previews`, below) before `release`. On PRs the same check stays non-blocking but posts a sticky PR comment when assets are stale so merge agents see it without opening CI logs.

## Version and build

- Version: `MARKETING_VERSION` in `Topkit.xcodeproj` (every target); `Topkit/Info.plist` reads it. Follows `version-numbers`: the first local build after a store release raises the last number (1.1 to 1.1.1), and that version goes to TestFlight and the store. TestFlight is only Tommy, so it never counts as shipped. Read what is live off App Store Connect.
- Build: the "Stamp Build Number" phase writes `git rev-list --count HEAD` + 1000 into the built bundle. The offset exists because the repo was re-rooted on 1 Sep 2026 (count restarted) while App Store Connect already held builds up to 253. Never lower it. Read the number off the built `Info.plist`, not the source one.

## Release notes and listing

- What's New: `fastlane/metadata/en-GB/release_notes.txt` (UK spelling) and `en-US` (US spelling), rewritten for every version in user words. Never ship "Initial release" again.
- `release`, `upload_metadata` and `upload_store_listing` push every metadata file, screenshot and review note in the repo with `force`. Screenshots and previews are gitignored: check `fastlane/screenshots` and `fastlane/app-previews` exist on this Mac and match live before running them.
- `upload_app_previews` uploads `fastlane/app-previews/<locale>/*.mp4` (max 3, file-name order) to the version in `MARKETING_VERSION`, or `version:1.1`. That version must already exist in App Store Connect and be editable (Prepare for Submission); the lane stops otherwise. Always dry-run first: `bundle exec fastlane upload_app_previews dry_run:true` is read-only and prints, per locale, which videos it keeps (same file already live), uploads and removes. A real run uploads each new video and waits until Apple has processed it before removing the old one. App Store Connect caps a set at 3, so in a full set a changed video's old copy is removed just before its replacement uploads (the dry run says "to make room"); if that upload fails the lane stops and that locale is one preview short until you run it again.
- `APP_STORE_REVIEW_NOTES.md` keeps the Guideline 2.4.5 auto-paste explanation on every submission.
