#import "DiscordBridge.h"

#if __has_include("discordpp.h")
#define DISCORDPP_IMPLEMENTATION
#include "discordpp.h"
#include <memory>

namespace {
struct Session {
    discordpp::Client client;
    NSInteger status = 1;
};
std::shared_ptr<Session> current;
}

BOOL BCDDiscordSDKAvailable(void) { return YES; }

void BCDDiscordConnect(uint64_t applicationID) {
    BCDDiscordDisconnect();
    current = std::make_shared<Session>();
    std::weak_ptr<Session> weak = current;
    current->client.SetApplicationId(applicationID);
    current->client.SetStatusChangedCallback([weak](auto status, auto error, int32_t) {
        if (auto session = weak.lock()) {
            if (status == discordpp::Client::Status::Ready) session->status = 2;
            else if (error != discordpp::Client::Error::None) session->status = -1;
            else session->status = 1;
        }
    });

    auto verifier = current->client.CreateAuthorizationCodeVerifier();
    discordpp::AuthorizationArgs args{};
    args.SetClientId(applicationID);
    args.SetScopes(discordpp::Client::GetDefaultPresenceScopes());
    args.SetCodeChallenge(verifier.Challenge());
    current->client.Authorize(args, [weak, applicationID, verifier](auto result, auto code, auto redirect) {
        auto auth = weak.lock();
        if (!auth) return;
        if (!result.Successful()) { auth->status = -1; return; }
        auth->client.GetToken(applicationID, code, verifier.Verifier(), redirect,
            [weak](auto exchanged, auto access, auto, auto tokenType, int32_t, auto) {
                auto connection = weak.lock();
                if (!connection) return;
                if (!exchanged.Successful()) { connection->status = -1; return; }
                connection->client.UpdateToken(tokenType, access, [weak](auto updated) {
                    if (auto active = weak.lock()) {
                        if (updated.Successful()) active->client.Connect();
                        else active->status = -1;
                    }
                });
            });
    });
}

void BCDDiscordDisconnect(void) {
    if (!current) return;
    BCDDiscordClear();
    current->client.AbortAuthorize();
    current->client.Disconnect();
    current.reset();
}

NSInteger BCDDiscordPoll(void) {
    discordpp::RunCallbacks();
    return current ? current->status : 0;
}

void BCDDiscordPublish(NSString *title, NSString *artist, uint64_t start, uint64_t end) {
    if (!current || current->status != 2) return;
    discordpp::Activity activity;
    activity.SetType(discordpp::ActivityTypes::Listening);
    const auto details = std::string_view(title.UTF8String ?: "");
    const auto state = std::string_view(artist.UTF8String ?: "");
    if (details.size() >= 2) activity.SetDetails(details);
    if (state.size() >= 2) activity.SetState(state);
    if (start > 0) {
        discordpp::ActivityTimestamps times;
        times.SetStart(start);
        if (end > start) times.SetEnd(end);
        activity.SetTimestamps(times);
    }
    current->client.UpdateRichPresence(activity, [](auto) {});
}

void BCDDiscordClear(void) {
    if (current && current->status == 2) current->client.ClearRichPresence();
}

#else

BOOL BCDDiscordSDKAvailable(void) { return NO; }
void BCDDiscordConnect(uint64_t applicationID) {}
void BCDDiscordDisconnect(void) {}
NSInteger BCDDiscordPoll(void) { return 0; }
void BCDDiscordPublish(NSString *title, NSString *artist, uint64_t start, uint64_t end) {}
void BCDDiscordClear(void) {}

#endif
