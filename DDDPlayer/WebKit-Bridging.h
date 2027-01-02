#include <curl/curl.h>
#include "CurlShim.h"
#import <TargetConditionals.h>

#if TARGET_OS_TV
// tvOS has WebKit, but its SDK has no headers for it. Only what LampaView uses is declared here;
// the classes are looked up at run time, after dlopen (see `Lampa.isAvailable`).
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#define RUNTIME_ONLY __attribute__((objc_runtime_visible)) NS_SWIFT_UI_ACTOR

RUNTIME_ONLY @interface WKFrameInfo : NSObject
@property (readonly, getter=isMainFrame) BOOL mainFrame;
@end

RUNTIME_ONLY @interface WKScriptMessage : NSObject
@property (readonly) id body;
@property (readonly) WKFrameInfo *frameInfo;
@end

RUNTIME_ONLY @interface WKNavigation : NSObject
@end

typedef NS_ENUM(NSInteger, WKUserScriptInjectionTime) {
    WKUserScriptInjectionTimeAtDocumentStart,
    WKUserScriptInjectionTimeAtDocumentEnd
};

RUNTIME_ONLY @interface WKUserScript : NSObject
- (instancetype)initWithSource:(NSString *)source injectionTime:(WKUserScriptInjectionTime)time forMainFrameOnly:(BOOL)mainFrameOnly;
@end

@class WKUserContentController, WKWebView;

NS_SWIFT_UI_ACTOR @protocol WKScriptMessageHandler <NSObject>
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message;
@end

NS_SWIFT_UI_ACTOR @protocol WKNavigationDelegate <NSObject>
@optional
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(null_unspecified WKNavigation *)navigation withError:(NSError *)error;
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView;
@end

NS_SWIFT_UI_ACTOR @protocol WKUIDelegate <NSObject>
@optional
- (void)webView:(WKWebView *)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completionHandler;
- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL result))completionHandler;
@end

RUNTIME_ONLY @interface WKUserContentController : NSObject
- (void)addUserScript:(WKUserScript *)script NS_SWIFT_NAME(addUserScript(_:));
- (void)addScriptMessageHandler:(id<WKScriptMessageHandler>)handler name:(NSString *)name;
@end

RUNTIME_ONLY @interface WKWebViewConfiguration : NSObject
@property (nonatomic, strong) WKUserContentController *userContentController;
@property (nullable, nonatomic, copy) NSString *applicationNameForUserAgent;
@property (nonatomic) BOOL allowsInlineMediaPlayback;
@end

RUNTIME_ONLY @interface WKWebView : UIView
- (instancetype)initWithFrame:(CGRect)frame configuration:(WKWebViewConfiguration *)configuration;
- (nullable WKNavigation *)loadRequest:(NSURLRequest *)request;
- (void)evaluateJavaScript:(NSString *)script completionHandler:(void (^ _Nullable)(id _Nullable, NSError * _Nullable))completion;
@property (nullable, nonatomic, weak) id<WKNavigationDelegate> navigationDelegate;
@property (nullable, nonatomic, weak) id<WKUIDelegate> UIDelegate;
@property (nonatomic, readonly, strong) UIScrollView *scrollView;
@property (nonatomic, getter=isInspectable) BOOL inspectable;
@end

NS_ASSUME_NONNULL_END
#endif
