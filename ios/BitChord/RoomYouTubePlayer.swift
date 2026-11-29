import SwiftUI
import UIKit
import WebKit

struct RoomYouTubePlayer: UIViewRepresentable {
    struct Command {
        let sequence: Int64
        let playing: Bool
        let position: Double
        let delay: Double
    }

    let video: YouTubeVideo
    let command: Command?
    let report: (Double?, String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(report: report) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // The room view is mounted only after the user taps Follow room playback.
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "roomPlayer")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .black
        let bundle = Bundle.main.bundleIdentifier?.lowercased() ?? "com.music.bitchord.ios"
        view.loadHTMLString(Self.page(videoID: video.id), baseURL: URL(string: "https://\(bundle)/"))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.report = report
        context.coordinator.update(command, in: view)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "roomPlayer")
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var report: (Double?, String?) -> Void
        private var command: Command?
        private var sentSequence: Int64?
        private var ready = false

        init(report: @escaping (Double?, String?) -> Void) { self.report = report }

        func update(_ incoming: Command?, in view: WKWebView) {
            command = incoming
            guard ready, let command, sentSequence != command.sequence else { return }
            sentSequence = command.sequence
            view.callAsyncJavaScript("return window.applyRoomState(position, playing, delay)",
                                     arguments: ["position": command.position, "playing": command.playing,
                                                 "delay": command.delay],
                                     in: nil, in: .page, completionHandler: nil)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            switch body["type"] as? String {
            case "ready":
                ready = true
                if let webView = message.webView { update(command, in: webView) }
            case "position":
                report(body["seconds"] as? Double, nil)
            case "error":
                report(nil, "YouTube could not play this room video. Use Watch on YouTube if embedding is unavailable.")
            case "blocked":
                report(nil, "Tap Play in the YouTube player to start watching.")
            default: break
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled {
                report(nil, "YouTube could not load the room player.")
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url, url.scheme == "https" {
                UIApplication.shared.open(url)
            }
            return nil
        }
    }

    private static func page(videoID: String) -> String {
        """
        <!doctype html>
        <html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#player{width:100%;height:100%;margin:0;background:#000}</style>
        </head><body><div id="player"></div>
        <script>
          let player, timer, anchor, target = 0, wantsPlay = false;
          function report(body) { window.webkit.messageHandlers.roomPlayer.postMessage(body); }
          function onYouTubeIframeAPIReady() {
            player = new YT.Player('player', {
              videoId: '\(videoID)',
              playerVars: { playsinline: 1, controls: 1, origin: window.location.origin },
              events: {
                onReady: () => report({type:'ready'}),
                onError: () => report({type:'error'}),
                onAutoplayBlocked: () => report({type:'blocked'})
              }
            });
          }
          window.applyRoomState = (position, playing, delay) => {
            clearTimeout(timer);
            target = position;
            wantsPlay = playing;
            anchor = performance.now() + delay * 1000;
            const apply = () => {
              const current = player.getCurrentTime();
              if (Math.abs(current - target) > 1.5) player.seekTo(target, true);
              if (wantsPlay) player.playVideo();
              else player.pauseVideo();
            };
            if (delay > 0) timer = setTimeout(apply, delay * 1000);
            else apply();
          };
          setInterval(() => {
            if (!player || typeof player.getCurrentTime !== 'function') return;
            const now = performance.now();
            const seconds = player.getCurrentTime();
            report({type:'position', seconds});
            if (wantsPlay && anchor && now - anchor > 3000 && player.getPlayerState() === YT.PlayerState.PLAYING) {
              const expected = target + (now - anchor) / 1000;
              if (Math.abs(expected - seconds) > 3 && expected < player.getDuration() - 1) {
                player.seekTo(expected, true);
              }
            }
          }, 1500);
        </script><script src="https://www.youtube.com/iframe_api"></script></body></html>
        """
    }
}
