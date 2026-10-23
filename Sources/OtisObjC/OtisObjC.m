#import "OtisObjC.h"

NSErrorDomain const OTSObjCExceptionErrorDomain = @"OTSObjCException";

@implementation OTSObjC

+ (BOOL)catchException:(NS_NOESCAPE void (^)(void))block
                 error:(NSError *_Nullable *_Nullable)error {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (error) {
            NSString *reason = exception.reason ?: @"";
            *error = [NSError errorWithDomain:OTSObjCExceptionErrorDomain
                                         code:1
                                     userInfo:@{
                NSLocalizedDescriptionKey: reason,
                @"OTSExceptionName": exception.name,
                @"OTSExceptionReason": reason,
            }];
        }
        return NO;
    }
}

@end
