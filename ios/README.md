# BitChord for iOS

This first native iOS port targets iPhone and iPad running iOS 17 or later. It uses SwiftUI, AVFoundation, MediaPlayer, and WebKit. The Xcode project has no third-party package dependencies.

## Run in Xcode

1. Open `ios/BitChord.xcodeproj` on a Mac with Xcode 16.4 or later.
2. Select the **BitChord** scheme and an installed iPhone simulator, then press **Run**.
3. For a physical device, choose your team under **Signing & Capabilities**. Set a unique bundle identifier if your team cannot use the default identifier. Select the connected iPhone and press **Run**.

To build the simulator target from Terminal, run this command from the repository root.

```sh
xcodebuild -project ios/BitChord.xcodeproj -scheme BitChord -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The workflow at `.github/workflows/ios.yml` runs the same build on macOS after the files are added to a GitHub repository. This source bundle contains no signed iPhone build.

## Try the current features

- Import a few audio files from **Library → +**. Tracks stay in the library after relaunch. Try searching the library, opening Now Playing, seeking, and changing tracks from the queue. Use a physical device to verify background audio and Lock Screen controls.
- In **YouTube**, accept the terms and paste a video link. Links work without a developer key. Some videos restrict embedding. The player sheet includes a **Watch on YouTube** link for those videos.
- To enable YouTube search, enable **YouTube Data API v3** for your Google Cloud project and create an API key restricted to that API and your iOS bundle identifier. Create the ignored file `ios/Config.local.xcconfig` with the setting below, then rebuild. The client key is included in the resulting app bundle, so keep the Google Cloud restrictions in place.

```xcconfig
YOUTUBE_API_KEY = YOUR_RESTRICTED_KEY
```

Search uses the public YouTube video catalog. Playback uses YouTube's foreground player. BitChord's Android YouTube Music account and recommendations, YouTube audio-only or offline playback, lyrics, crossfade and Automix, external account integrations, Listen Together, and Android library database migration are outside this first version.

## Source

The iOS app icon is adapted from the Android launcher image in [BitChord](https://github.com/hgurjar-creater/BitChord/tree/a085ac6fa7690f017f10ad49a22992c68061cd5f). The port follows the repository's [GPLv3 license](../LICENSE). Copy the `ios` directory and the iOS workflow into your fork to continue development.
