#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Stands in for iOS's EXExtensionContextImplementation in HostPingGuardTests.
@interface VKFakeHostContext : NSObject
/// 0: runs the callback; 1: throws before running it (the phones' crash); 2: runs it, then throws;
/// 3: keeps the callback and runs it later (the ping's reply), see -reply.
@property (nonatomic) NSInteger mode;
- (void)_willPerformHostCallback:(void (^)(void))callback;
- (void)reply;
@end

/// Opens like iOS does: the callback is a block on this function's stack, gone once it returns. Counts into `runs`.
void VKOpenWithStackBlock(VKFakeHostContext *context, NSInteger *runs);

/// Overwrites the stack where VKOpenWithStackBlock's block lived.
void VKScribbleStack(void);

/// Calls an Objective-C block that may throw, and returns the exception's reason (Swift can't catch NSException).
NSString *_Nullable VKCatchException(void (^NS_NOESCAPE block)(void));

NS_ASSUME_NONNULL_END
