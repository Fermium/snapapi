# Releasing SnapAPI

Releases work as in [fermium-kit](https://github.com/Fermium/fermium-kit/blob/v0.4.5/docs/RELEASING.md): push a tag `vX.Y.Z` on `main`.

0.1.0 is on GitHub only. It was packaged and notarised on a Mac, because the repo has no secrets, and its release workflow was cancelled.

## Before the first automatic release

1. Make the update key with Sparkle's `generate_keys --account snapapi`. Put the public key in `Resources/Info.plist` as `SUPublicEDKey`. Until it is there the app has no updater and About hides the update controls.
2. Add the repo secrets the other apps have: `DEVELOPER_ID_P12`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_KEY_P8`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID`, `SPARKLE_ED_KEY`, `FERMIUM_PUBLISH_TOKEN` and `TAP_GITHUB_TOKEN`. Without them CI signs ad hoc.
3. Add the app to fermium.ltd.uk.
4. Try the workflow by hand: it runs dry, publishing nothing.
5. The release copies `packaging/homebrew/snapapi.rb` to the tap.

`Resources/SnapAPI.entitlements` has the camera and Apple events, which the hardened runtime needs.
