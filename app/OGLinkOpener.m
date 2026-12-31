#import "OGLinkOpener.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>

void OGOpenLink(NSURL *link, void (^failed)(void))
{
    UIApplication *application = [UIApplication sharedApplication];
    SEL selector = NSSelectorFromString(@"openURL:options:completionHandler:");
    if ([application respondsToSelector:selector])
    {
        void (^completion)(BOOL) = ^(BOOL opened)
        {
            if (!opened && failed != nil)
                failed();
        };
        ((void (*)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL)))objc_msgSend)(application, selector, link, @{}, completion);
        return;
    }
    if (![application openURL:link] && failed != nil)
        failed();
}
