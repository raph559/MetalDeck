#import <UIKit/UIKit.h>
#import "PinguinEngine.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MetalSessionKind) {
    MetalSessionSteam,
    MetalSessionSteamDeck,
    MetalSessionSteamDeckCPU,
    MetalSessionSteamHidden,
    MetalSessionMines,
    MetalSessionGears,
    MetalSessionCube,
    MetalSessionX86Cube,
    MetalSessionOpenGL,
    MetalSessionDesktop,
};

// One Linux session at a time, fullscreen in landscape: the X server's screen, the performance HUD, touch, keyboard
// and controller input. The controller and its screen live as long as the process, because the engine keeps the
// screen as its Vulkan presenter.
@interface MetalSessionController : UIViewController
@property(class, nonatomic, readonly) MetalSessionController *shared;
// One engine per process: iOS authorizes the JIT region once per launch.
@property(class, nonatomic, readonly) PinguinEngine *engine;
// The session's lines, on the main queue.
@property(nonatomic, copy, nullable) void (^lineHandler)(NSString *line);
// After a session has stopped and the controller was dismissed.
@property(nonatomic, copy, nullable) void (^endHandler)(void);
@property(nonatomic, readonly) BOOL running;
- (void)presentSession:(MetalSessionKind)kind from:(UIViewController *)presenter;
- (void)stop;

// The app's own standard error, and that of the libraries in it, goes to NativeHost.log beside the engine's logs.
// Call before UIApplicationMain.
+ (void)redirectHostErrors;
// iOS refuses GPU work from an app that is not in front and kills apps that use CPU in the background: guest threads
// and Vulkan submissions pause at safe points until the app is in front again.
+ (void)sceneWillResignActive;
+ (void)sceneDidBecomeActive;
@end

NS_ASSUME_NONNULL_END
