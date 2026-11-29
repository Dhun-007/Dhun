# BitChord for iOS

BitChord targets iPhone and iPad running iOS 17 or later. The native app uses SwiftUI, AVFoundation, MediaPlayer, and WebKit. The Xcode project has no third-party package dependencies.

## Run in Xcode

1. Open `ios/BitChord.xcodeproj` on a Mac with Xcode 16.4 or later.
2. Select the **BitChord** scheme and an installed iPhone simulator, then press **Run**.
3. For a physical device, choose your team under **Signing & Capabilities**. Set a unique bundle identifier if your team cannot use the default identifier. Select the connected iPhone and press **Run**.

To build the simulator target from Terminal, run this command from the repository root.

```sh
xcodebuild -project ios/BitChord.xcodeproj -scheme BitChord -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The [iOS GitHub Actions workflow](https://github.com/hgurjar-creater/BitChord/actions/workflows/ios.yml?query=branch%3Aios-port) tests the lyrics parser, beat analysis, and YouTube link handling, then installs and starts the app on an iPhone simulator. The device job compiles the app for arm64 and publishes `BitChord-unsigned.ipa`. The IPA needs Apple signing before installation. On Windows, AltStore Classic can sign and sideload using your own Apple Account. [AltStore Classic setup for Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)

## Try the current features

- Import audio from **Library → +**, or download a direct HTTPS audio file you have permission to save using **Library → Download audio**. The file stays in the library for offline playback.
- In **Now Playing**, set a crossfade from 0 to 12 seconds. Automix uses beat estimates from both files to match closely related tempos. When a beat grid is uncertain, it falls back to the crossfade setting.
- In **Now Playing → Lyrics**, import an `.lrc` file or request a match from LRCLIB. Embedded lyrics are read where supported by the audio file, and enhanced LRC word timing is displayed when available. A saved lyrics match remains available offline.
- In **Library → Library settings**, import a BitChord for Android JSON export to view its listening archive and apply the exported crossfade setting. The Android export contains settings and listening data. Move the actual audio files separately through Files.
- In **Library → Library settings → ListenBrainz**, connect with your ListenBrainz token to scrobble qualifying local listens. The token is stored in Keychain.
- In **YouTube**, accept the terms and paste a video link. Links work without a developer key. Some videos restrict embedding. The player sheet includes a **Watch on YouTube** link for those videos.

## Configure Google services

Enable **YouTube Data API v3** in your Google Cloud project. To enable search, create an API key restricted to that API and your iOS bundle identifier. To enable Google sign-in, create an iOS OAuth client matching the app's bundle identifier, configure the consent screen, and allow test users if the project is in testing mode. In the ignored `ios/Config.local.xcconfig` file, set the entries for the services you want, then rebuild.

```xcconfig
YOUTUBE_API_KEY = YOUR_RESTRICTED_KEY
GOOGLE_OAUTH_CLIENT_ID = 123-example.apps.googleusercontent.com
GOOGLE_OAUTH_CALLBACK_SCHEME = com.googleusercontent.apps.123-example
```

The Google client ID and restricted API key are included in a configured build. BitChord requests read-only playlist access and uses the iOS system browser for sign-in. Search uses the public YouTube video catalog, and playback uses YouTube's foreground player. Private videos may require opening the link in YouTube and signing in there.

## Android features still pending

The iOS version has no YouTube Music recommendation feed, YouTube audio-only or offline playback, Spotify, Discord, Last.fm, Listen Together, or raw Android database import. Automix uses an iOS beat detector and does not include the Android vocal model. Physical-device playback, Lock Screen controls, personal signing, and live Google and ListenBrainz account flows need verification using a device and configured accounts.

## Source

The iOS app icon is adapted from the Android launcher image in [BitChord](https://github.com/hgurjar-creater/BitChord/tree/a085ac6fa7690f017f10ad49a22992c68061cd5f). The port follows the repository's [GPLv3 license](../LICENSE). Copy the `ios` directory and the iOS workflow into your fork to continue development.
