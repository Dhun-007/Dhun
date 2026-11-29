# Dhun for iOS

Dhun targets iPhone and iPad running iOS 17 or later. The native app uses SwiftUI, AVFoundation, MediaPlayer, and WebKit. The Xcode project has no third-party package dependencies. This update follows [BitChord Android v1.10.1](https://github.com/kushagrasinghx/BitChord/releases/tag/v1.10.1).

## Run in Xcode

1. Open `ios/BitChord.xcodeproj` on a Mac with Xcode 16.4 or later.
2. Select the **BitChord** scheme and an installed iPhone simulator, then press **Run**.
3. For a physical device, choose your team under **Signing & Capabilities**. Set a unique bundle identifier if your team cannot use the default identifier. Select the connected iPhone and press **Run**.

To build the simulator target from Terminal, run this command from the repository root.

```sh
xcodebuild -project ios/BitChord.xcodeproj -scheme BitChord -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The [iOS GitHub Actions workflow](https://github.com/Dhun-007/Dhun/actions/workflows/ios.yml) tests lyrics, beat analysis, YouTube links, room timing, and Android database import, then installs and starts the app on an iPhone simulator. The device job compiles the app for arm64 and publishes `BitChord-unsigned.ipa`. The IPA needs Apple signing before installation. On Windows, AltStore Classic can sign and sideload using your own Apple Account. [AltStore Classic setup for Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)

## Try the current features

- **Home**, **Search**, and **Radio** connect to Apple Music for full-track streaming, album and playlist tracks, artist pages and stations, charts, recent listening, and personalized recommendations. Tap **Connect Apple Music** to grant access. Playback requires an eligible Apple Music subscription. Authorize the exact bundle identifier in the Apple developer portal under **Identifiers → App Services → MusicKit**, select your signing team, and run on an iPhone. MusicKit generates its developer token automatically. [Apple’s MusicKit setup](https://developer.apple.com/help/account/services/musickit/)
- **Home → Play an audio link** streams direct HTTPS audio or HLS that you have access to. **Library settings → Playback → Direct stream quality** sets separate bitrate preferences for all networks and metered networks. The setting applies when the server offers adaptive variants.
- **Search** also shows official YouTube video results when a restricted API key is configured and you have accepted the YouTube terms in the app. Dhun displays the best thumbnail returned for the video.
- **Home → BitChord Source** connects to a compatible HTTPS BitChord add-on. Enter its base address or manifest URL, search for a song, and tap it to start streaming in Dhun's native player with provider artwork. Search results populate the queue, with stream links resolved as tracks play. The source needs to allow access for Dhun and provide a clear HTTPS audio file or HLS stream. The current client supports sources with a manifest and the BitChord JSON search and stream endpoints.
- The BitChord Source screen can check the source's search connection and lets you choose quality tiers provided by its manifest. Quality selection applies to searches and resolved streams in that queue. For add-ons that allow downloads, hold a result and choose **Save offline** to queue a direct audio file while retaining its catalog metadata.
- Import audio from **Library → +**, or use **Library → Download audio** for direct HTTPS audio files you have permission to save. Downloads support background transfers, a Wi-Fi preference, and retry from the queue. Finished files stay in your library for offline playback.
- In **Collections**, like tracks, edit playlists, and browse albums in disc and track order. The **Radio** tab can shuffle your library, liked tracks, or tracks by one artist, and links to online YouTube Music discovery.
- In **Now Playing**, edit the upcoming queue, use repeat and shuffle, change speed, skip silence, set a sleep timer with an optional closing fade, and inspect local source audio statistics. Crossfade can range from 0 to 12 seconds. Automix uses beat estimates from both files to match closely related tempos and falls back to the crossfade setting when a beat grid is uncertain. With both transition effects off, the player preloads the next local track for continuous playback.
- In **Now Playing → Lyrics**, import an `.lrc` file or request a match from LRCLIB. Embedded lyrics and enhanced LRC word timing are displayed when available. Saved lyrics remain available offline. Select a few lines to share as text or make a short captioned video with the matching local audio.
- **Now Playing → Motion artwork** accepts a local MP4 loop up to 30 seconds and 40 MB. To show motion clips provided by an add-on in `canvasURL` or `motionArtworkURL`, enable **Load motion artwork from sources** in Playback settings. Motion artwork plays silently in the foreground and respects Reduce Motion. The audio stats screen also shows the active output route and actual session sample rate.
- **Playback → Equalizer** offers bass, mid, and treble adjustment and presets for supported local audio. The effect uses Dhun's local playback pipeline.
- **Library → Library settings → Replay** shows your yearly listening totals and rankings and plays a swipeable Replay Story. Export each device’s Replay file to Files, then import it on devices where you want to combine the reports. A newer export from the same installation updates its contribution. Best Part uses listening activity on the current device.
- In **Library → Library settings**, import a BitChord for Android JSON export to view its listening archive and apply the exported crossfade setting. The Android export contains settings and listening data. Move the actual audio files separately through Files.
- **Android store files** also accepts the Android app's original `bitchord_local_playlists.xml`, `bitchord_settings.xml`, local playlist JSON arrays, and `listening/YYYY-MM.json` files. Playlist links open through YouTube. A standalone Android MediaStore SQLite database with a `files` table can populate the searchable media archive. Copy or export a checkpointed database file that contains the data you want. MediaStore supplies metadata, and audio still comes through **Import audio**.
- In **Library → Library settings → ListenBrainz**, connect with your ListenBrainz token to scrobble qualifying local listens. The token is stored in Keychain.
- In **Library → Library settings → Last.fm**, enter your own Last.fm API key and shared secret, authorize in the browser, return to Dhun, and tap **Finish connecting**. The app keeps the credentials and session in Keychain and scrobbles qualifying local tracks with embedded title and artist metadata. Both scrobblers retain retryable submissions for the connected account.
- In **YouTube**, accept the terms and paste a video link. Links work without a developer key. Some videos restrict embedding. The player sheet includes a **Watch on YouTube** link for those videos.
- **Discover music** shows regional trending videos and genre results when the Data API is configured. Open the YouTube Music link there for your first-party personalized feed.
- **Listen Together** connects to the BitChord room service. Use the same HTTPS server as the person sharing the room code. Open the room and tap **Follow room playback** to watch the visible, synchronized YouTube player. Each device follows after an explicit tap, and individual videos must permit embedding.

## Configure Google services

Enable **YouTube Data API v3** in your Google Cloud project. To enable search, create an API key restricted to that API and your iOS bundle identifier. To enable Google sign-in, create an iOS OAuth client matching the app's bundle identifier, configure the consent screen, and allow test users if the project is in testing mode. In the ignored `ios/Config.local.xcconfig` file, set the entries for the services you want, then rebuild.

```xcconfig
YOUTUBE_API_KEY = YOUR_RESTRICTED_KEY
GOOGLE_OAUTH_CLIENT_ID = 123-example.apps.googleusercontent.com
GOOGLE_OAUTH_CALLBACK_SCHEME = com.googleusercontent.apps.123-example
```

The Google client ID and restricted API key are included in a configured build. BitChord requests read-only playlist access and uses the iOS system browser for sign-in. Search uses the public YouTube video catalog, and playback uses YouTube's foreground player. Private videos may require opening the link in YouTube and signing in there.

## Configure Spotify

Create or use an iOS Spotify developer application and set `SPOTIFY_CLIENT_ID` in `ios/Config.local.xcconfig`. Configure the application's iOS bundle identifier and add allowed test accounts where required.

- If your iOS application registration supports a custom callback, register `bitchord-spotify://callback`.
- For HTTPS callbacks, set `SPOTIFY_REDIRECT_HOST` to a domain you control. Register `https://YOUR_HOST/spotify/callback`, enable the Associated Domains capability in Xcode for `applinks:YOUR_HOST`, and publish Apple's association file for that path and your signed application. This build uses the HTTPS browser callback on iOS 18 or later.

Spotify playlists and Liked Songs load after authorization. Playback can open in Spotify or use Spotify Premium remote playback on an active device. [Spotify redirect URIs](https://developer.spotify.com/documentation/web-api/concepts/redirect_uri) · [Spotify iOS setup](https://developer.spotify.com/documentation/ios/getting-started)

## Configure Discord Rich Presence

The default build can share the current track through the iOS share sheet. Rich Presence uses the Discord Social SDK in an SDK-enabled build. Obtain access to an approved Social SDK application and download its native iOS package from Discord. Add the Discord framework for the platforms you build to the BitChord target, with embedding configured as directed by Discord. Add the package's header directory containing `discordpp.h` to **Header Search Paths** and set `DISCORD_APPLICATION_ID` in `ios/Config.local.xcconfig`. Enable public-client PKCE in that application and register `discord-APP_ID:/authorize/callback`. Once connected, the bridge publishes local-track title, artist, and timestamps. The stock CI workflow builds the share-sheet variant without the Discord SDK. [Discord mobile account linking](https://github.com/discord/discord-api-docs/blob/main/developers/discord-social-sdk/development-guides/account-linking-on-mobile.mdx)

YouTube embeds run in the foreground. YouTube audio extraction, background playback, and offline downloads are outside the official integration. Automix uses an iOS beat detector. Physical-device testing and end-to-end provider account verification require signed hardware and configured accounts. [YouTube developer policies](https://developers.google.com/youtube/terms/developer-policies)

## Android feature differences

- Dhun uses the official YouTube player for video. Native YouTube Music Radio, YouTube Music’s personalized feed, YouTube Premium audio quality controls, and YouTube’s analytics-based Best Part are unavailable through that player. Apple Music supplies Dhun’s charts and recommendations. BitChord add-ons can supply tracks for native playback. Built-in JioSaavn catalog access still requires a provider-supported integration.
- Replay can combine exported Dhun history through Files. Automatic Google Drive synchronization with BitChord Android remains unimplemented.
- Android Auto, Android USB exclusive and bit-perfect output, and Android executable playback plug-ins are outside this iOS implementation.

## Source

The iOS app icon is adapted from the Android launcher image in [BitChord](https://github.com/hgurjar-creater/BitChord/tree/a085ac6fa7690f017f10ad49a22992c68061cd5f). The port follows the repository's [GPLv3 license](../LICENSE).
