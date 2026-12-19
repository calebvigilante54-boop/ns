# AfterDark

AfterDark is an 18+ SwiftUI chat app for fictional adult roleplay and image generation. It builds an **unsigned iOS IPA** with GitHub Actions; install it with a compatible sideloading tool. An unsigned IPA is not installable by tapping it on an iPhone and is not an App Store build.

Choose from four fictional adult characters—Mira, Elias, Quinn, or Sora—or create your own with a name, adult age, persona, and image appearance. Custom character profiles are saved on the device. The selected character guides chat replies and image prompts. Changing characters after a conversation starts asks for confirmation and begins a fresh chat.

The companion website source lives in `docs/`; the Pages workflow deploys it when GitHub Pages is enabled for the repository. Browse five original illustrated fictional-adult characters, search by category, create custom profiles with optional locally stored portrait uploads, and start a dedicated chat. Sophie Rain is an original fictional character, not a depiction of the real person with that name. The site supports free classic image generation without sign-in (rate-limited by the provider) and chat with free-eligible models through Pollinations Pay. Chat requests use a $0 generation budget, but a provider account and available Quest/free balance may still be required. Alternatively, connect the website to the self-hosted notebook backend described below to run open-weight chat and image models on a Colab or Kaggle GPU.

## Run your own website models

Open `notebooks/afterdark_self_hosted_ai.ipynb` in Google Colab or Kaggle, enable a GPU (and Internet access in Kaggle), and run the cells in order. The setup downloads and warms the models, then starts a temporary authenticated API and Cloudflare tunnel; its first run can take several minutes. Paste the displayed HTTPS URL and one-time token into the website's **Use my self-hosted notebook AI** panel. This connection runs Qwen 2.5 1.5B Instruct chat and SDXL Turbo image generation on the notebook GPU and may use several gigabytes of VRAM.

Notebook runtimes and tunnel URLs are temporary and can disconnect or be subject to free-tier limits. Keep the token private: anyone with it can use the running GPU. Requests travel through Cloudflare's tunnel to your notebook. This runs existing open-weight models; it does not train a new model or guarantee unrestricted output. Review model licenses and current provider/platform terms.

## Build and download

1. Open the **Actions** tab and run **Build unsigned iOS IPA** (or push an iOS source/project change to `main`).
2. Open the completed workflow run and download the `afterdark-unsigned-ipa` artifact.

The workflow builds the app with signing disabled. It does not publish a release or include an Apple provisioning profile.

## Connect a provider account

On first launch, confirm that you are 18 or older. Tap **Connect account** and approve the device code at Pollinations. The app asks for generation-only access, defaults the approved key to a $1 budget and 7-day expiry, and stores the resulting user-authorized key in iOS Keychain. Review or change those limits on the provider consent screen. No shared API secret is embedded in the app.

Text and image models are discovered from Pollinations' **free** model catalog. Availability depends on the provider and your account's Quest balance; free access is not guaranteed. You can revoke the app key from your Pollinations account. Provider pricing, rate limits, moderation, and content policies still apply.

## Content and privacy

The app is intended for adults. Characters must be fictional, consenting adults; do not request sexual content involving minors, non-consensual real people, or other prohibited content. This app does not bypass provider safeguards, and models may refuse or filter requests.

Prompts and conversation text are sent to Pollinations when using the provider-backed chat, or to the connected notebook through its temporary Cloudflare tunnel when using self-hosted models. Chat history stays in the app's memory for the current session; it is not uploaded as an app-managed conversation history. Custom character profiles are stored locally on the device or browser. Website provider credentials and the notebook token are kept in tab session storage. Generated images are provided by the selected model service. Read the relevant provider and platform terms and privacy policies before use.

## Project

- `project.yml` — XcodeGen project definition
- `Sources/AfterDark/AfterDarkApp.swift` — SwiftUI app and provider integration
- `.github/workflows/ios-build.yml` — unsigned IPA build and artifact upload
- `docs/` — static companion website and Pages deployment source
- `server/notebook_ai.py` — authenticated FastAPI backend for notebook model inference
- `notebooks/afterdark_self_hosted_ai.ipynb` — Colab/Kaggle setup and temporary tunnel
