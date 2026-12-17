<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

# DSH Lite

DSH Lite is a slimmed-down, **Android-only working client** forked from upstream [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go). It keeps the DeepSeek Harness on-device engine and installs independently, so it can coexist with the official DSH Go app on the same phone.

- **Repository:** <https://github.com/VTC88/dsh-Go-Lite>
- **Upstream repository:** <https://github.com/ccch1mneyyy/dsh-Go>
- **Original author:** `ccch1mneyyy`
- **License:** [AGPL-3.0](LICENSE)

## What stays

- **On-device engine and remote hosts:** runs the local DSH engine on Android through PRoot / direct launch, and connects to DSH on a computer or server over SSH or DSH Remote.
- **Chat and control:** phone control, voice input and calls, model/provider management, interactive cards, and timeline steering.
- **Extensions:** plugins, the plugin market, connectors, MCP, and media generation.
- **Automation and developer tools:** scheduled tasks / Bots, terminal, workspaces, subagents, and agent teams.
- **Interface:** one-tap switching between the native UI and the official web UI, with basic light/dark themes, accents, and wallpapers.

## What was removed

- iOS, HarmonyOS, and the Windows desktop app.
- Companion house, porch social, Whale Island 3D, and desktop pets.
- Tavern.
- Workshop / theme packs, the forum / community, and share replay.
- Anonymous usage statistics and official self-update.
- External agents and Hive.

## Install and cloud builds

Run the **`Release APK`** workflow manually in GitHub Actions (`workflow_dispatch`):

1. Open **Actions → Release APK → Run workflow** and enter a version name (default `2.1.0-lite.1`).
2. The workflow runs on a free `ubuntu-latest` runner, installs Flutter, Java 17, Node, and the Android SDK/NDK, builds the arm64 runtime, and packages the APK.
3. When it finishes, download **`dsh-lite-<version>-arm64.apk`** from that run's Artifacts (kept for 14 days); `SHA256SUMS` is included for verification.
4. Builds use Gradle debug signing by default and can be sideloaded directly. If the repository configures all four Secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`, the workflow automatically signs the APK with that release key instead.
5. With `upload_release` set to `true`, the workflow creates or uploads to the matching GitHub Release (`v<version>`).

DSH Lite uses application ID `io.github.vtc88.dsh_lite`, display name `DSH Lite`, and URL scheme `dshlite://`, so it can coexist with official DSH Go without sharing data. Requirements: Android 8.0 (API 26) or later on an `arm64` device.

## Documentation

- [Architecture and code map](docs/architecture.md)
- [User guide](docs/guide/README.md)
- [Security](SECURITY.en.md) · [Contributing](CONTRIBUTING.en.md)

## Credits and license

DSH Lite is modified from [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go), originally created by `ccch1mneyyy`, and is released under the [GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE). DSH Lite is an unofficial community client built on DeepSeek Harness and is not affiliated with DeepSeek.
