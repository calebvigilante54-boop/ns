# AfterDark

AfterDark is an 18+ SwiftUI chat app for fictional adult roleplay and image generation. It builds an **unsigned iOS IPA** with GitHub Actions; install it with a compatible sideloading tool. An unsigned IPA is not installable by tapping it on an iPhone and is not an App Store build.

Choose from four fictional adult characters—Mira, Elias, Quinn, or Sora—or create your own with a name, adult age, persona, and image appearance. Custom character profiles are saved on the device. The selected character guides chat replies and image prompts. Changing characters after a conversation starts asks for confirmation and begins a fresh chat.

The companion website source lives in `docs/`; the Pages workflow deploys it when GitHub Pages is enabled for the repository. It supports free classic image generation without sign-in (rate-limited by the provider) and chat with free-eligible models through Pollinations Pay. Chat requests use a $0 generation budget, but a provider account and available Quest/free balance may still be required.

## Build and download

1. Open the **Actions** tab and run **Build unsigned iOS IPA** (or push an iOS source/project change to `main`).
2. Open the completed workflow run and download the `afterdark-unsigned-ipa` artifact.

The workflow builds the app with signing disabled. It does not publish a release or include an Apple provisioning profile.

## Connect a provider account

On first launch, confirm that you are 18 or older. Tap **Connect account** and approve the device code at Pollinations. The app asks for generation-only access, defaults the approved key to a $1 budget and 7-day expiry, and stores the resulting user-authorized key in iOS Keychain. Review or change those limits on the provider consent screen. No shared API secret is embedded in the app.

Text and image models are discovered from Pollinations' **free** model catalog. Availability depends on the provider and your account's Quest balance; free access is not guaranteed. You can revoke the app key from your Pollinations account. Provider pricing, rate limits, moderation, and content policies still apply.

## Content and privacy

The app is intended for adults. Characters must be fictional, consenting adults; do not request sexual content involving minors, non-consensual real people, or other prohibited content. This app does not bypass provider safeguards, and models may refuse or filter requests.

Prompts and conversation text are sent to Pollinations when you generate a response. Chat history stays in the app's memory for the current session; it is not uploaded as an app-managed conversation history. Custom character profiles are stored locally on the device or browser. The website keeps its user-authorized provider token in session storage. Generated images are provided by the model service. Read the provider's current terms and privacy policy before use.

## Project

- `project.yml` — XcodeGen project definition
- `Sources/AfterDark/AfterDarkApp.swift` — SwiftUI app and provider integration
- `.github/workflows/ios-build.yml` — unsigned IPA build and artifact upload
- `docs/` — static companion website and Pages deployment source
