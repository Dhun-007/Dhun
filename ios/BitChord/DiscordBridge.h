#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL BCDDiscordSDKAvailable(void);
void BCDDiscordConnect(uint64_t applicationID);
void BCDDiscordDisconnect(void);
NSInteger BCDDiscordPoll(void);
void BCDDiscordPublish(NSString *title, NSString *artist, uint64_t start, uint64_t end);
void BCDDiscordClear(void);

NS_ASSUME_NONNULL_END
