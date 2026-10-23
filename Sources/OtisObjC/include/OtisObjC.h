#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Error domain for NSExceptions converted by +[OTSObjC catchException:error:].
extern NSErrorDomain const OTSObjCExceptionErrorDomain;

@interface OTSObjC : NSObject

/// Runs `block`; if it raises an NSException, returns NO and fills `error`
/// (code 1; userInfo: NSLocalizedDescriptionKey = reason, "OTSExceptionName",
/// "OTSExceptionReason"). Swift frames inside `block` are unwound without ARC
/// cleanup, so keep the block to a single framework call.
+ (BOOL)catchException:(NS_NOESCAPE void (^)(void))block
                 error:(NSError *_Nullable *_Nullable)error;

@end

NS_ASSUME_NONNULL_END
