#import <UIKit/UIKit.h>
#import "PinguinEngine.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MetalSessionKind) {
    MetalSessionMines,
    MetalSessionGears,
    MetalSessionCube,
    MetalSessionX86Cube,
    MetalSessionOpenGL,
    MetalSessionDesktop,
};

// What the screen shows, which sets what the menu button does: a test session has a UIKit menu with Stop session; a
// Steam game opens the app's own menu over it.
typedef NS_ENUM(NSInteger, MetalScreenMode) {
    MetalScreenTest,
    MetalScreenGame,
};

// The X server's screen with the performance HUD, touch, keyboard and controller input. Its view stays in the window
// under the home for the whole process, because the engine keeps the screen as its Vulkan presenter.
@interface MetalSessionController : UIViewController
@property(class, nonatomic, readonly) MetalSessionController *shared;
// One engine per process: iOS authorizes the JIT region once per launch.
@property(class, nonatomic, readonly) PinguinEngine *engine;
// The session's lines, on the main queue.
@property(nonatomic, copy, nullable) void (^lineHandler)(NSString *line);
// After a test session has stopped.
@property(nonatomic, copy, nullable) void (^endHandler)(void);
// A touch on the menu button over a game: the app opens its menu, as the PS button does.
@property(nonatomic, copy, nullable) void (^menuHandler)(void);
// The dark glass ⋯ that opens MetalDeck's menu over a game; a game's launch screen shows the same one in the same place.
+ (UIButton *)menuButton NS_SWIFT_NAME(makeMenuButton());
// In the screen's top right corner, past the safe area: its 36 point disc stays inside the display's rounded corner,
// and the sensor housing is midway up a side, not in a corner.
+ (void)placeMenuButton:(UIButton *)button inView:(UIView *)view NS_SWIFT_NAME(placeMenuButton(_:in:));
// The on-screen controls, over the whole display above the screen, under the menu button.
- (void)addControlsView:(UIView *)view;
@property(nonatomic) MetalScreenMode mode;
// Whether the screen is in front of the home: the HUD and the keyboard follow it.
@property(nonatomic) BOOL screenShown;
@property(nonatomic, readonly) BOOL running;

// The session menu's settings, for the home's quick access. Each is saved, applied to the screen at once where the
// screen can take it, and shown in the session menu, so the two never disagree.
@property(nonatomic) BOOL hudShown;
@property(class, nonatomic, readonly) NSArray<NSString *> *hudMetricNames;
- (BOOL)hudMetricEnabledAtIndex:(NSInteger)index NS_SWIFT_NAME(hudMetricEnabled(at:));
- (void)setHudMetricAtIndex:(NSInteger)index enabled:(BOOL)enabled NS_SWIFT_NAME(setHudMetric(at:enabled:));
- (void)resetHudMetrics;
// The game over the whole display, rounded corners included; off, the full height between the safe area's sides,
// with the X screen resized to that shape. At once.
@property(nonatomic) BOOL fullScreen;
@property(nonatomic) NSInteger upscaler;
// The share of the display's width and height the X screen has, in percent, 25 to 100 (native): games pick their
// resolution from it. At once. Not saved: GameResolution keeps the general one and each game's, and sets it.
@property(nonatomic) double renderScale;
// The frames a second shown, 0 for the screen's highest. At once.
@property(nonatomic) NSInteger frameLimit;
// Frame generation: a preset, or GenerationOff, and the multiplier, 2 to 4 or 0 for auto. Both are saved for the next
// game, and while a game is on the screen they apply at once, generation starting or stopping included.
@property(nonatomic) NSInteger generationMode;
@property(nonatomic) NSInteger multiplier;
@property(nonatomic, readonly) BOOL generating;
@property(nonatomic, readonly) BOOL gameOnScreen;
@property(nonatomic, readonly) NSInteger autoFactor;  // auto's multiplier now, while frames are made
@property(nonatomic, readonly) NSInteger fastestRate;
@property(class, nonatomic, readonly) NSArray<NSString *> *upscalerNames;
@property(class, nonatomic, readonly) NSArray<NSString *> *upscalerNotes;
@property(class, nonatomic, readonly) NSArray<NSString *> *generationNames;
// generationNames' last: the presets come before it.
@property(class, nonatomic, readonly) NSInteger generationOff;
// After a setting changes, and when frames start or stop being made.
@property(nonatomic, copy, nullable) void (^settingsChanged)(void);
// x3 and x4 make the game draw fewer than 10 frames a second at a low limit: the engine takes them as less.
- (BOOL)multiplierFits:(NSInteger)multiplier;
- (void)toggleKeyboard;

// A test session, started at once; the caller shows the screen. endHandler runs once it has stopped.
- (void)startTestSession:(MetalSessionKind)kind;
- (void)stop;

// The background Steam session: the screen is set up to take the X server's display; nothing is shown.
- (void)prepareSteamSession;
- (void)attachScreen:(int)fd;
// ready runs once on the main queue when the game shows an image: its first frame from the GPU, or X frames that keep
// coming from a program drawing through X, or after limit seconds. A Unity game can take minutes before its first frame.
- (void)whenGameShowsWithin:(NSTimeInterval)limit ready:(void (^)(void))ready;
// Triggers whenGameShowsWithin: early when a static X11 window is waiting for input.
- (void)revealWaitingGame:(NSString *)from;
// After the engine stopped the Steam session.
- (void)steamSessionEnded;
// Before a Steam game starts: frame generation as the settings say now, since the engine paces each game from them
// as it launches it. After it ends, no frames are made over Steam's own window.
- (void)prepareGameScreen;
- (void)endGameScreen;
// A line over the bottom of the game while it loads; nil hides it.
@property(nonatomic, copy, nullable) NSString *loadingText;
// Frames the game presented from the GPU so far, and X11 frames received from the X server.
@property(nonatomic, readonly) uint64_t gameFrames;
@property(nonatomic, readonly) uint64_t xFrames;
// A tap the on-screen controls took on a stick's area but leave to the game: the screen takes it as its own touch, the
// pointer going there and the left button clicking.
- (void)passTap:(UITouch *)touch event:(nullable UIEvent *)event NS_SWIFT_NAME(passTap(_:event:));
// The X screen's size in pixels, zero before its first frame, and the size in points of the view showing it.
@property(nonatomic, readonly) CGSize xScreenSize;
@property(nonatomic, readonly) CGSize shownScreenSize;
// Steam's X screen: the display's landscape pixels, at renderScale.
- (NSString *)steamGeometryForWindow:(UIWindow *)window;
// The size the X screen is asked to have now, WIDTHxHEIGHT; nil without a window.
@property(nonatomic, readonly, nullable) NSString *xScreenGeometry;
// then runs on the main queue once the X screen's resizes asked so far are done.
- (void)afterResizes:(void (^)(void))then;
// After each resize of the Steam session's X screen the server took, on the main queue: its size, and the renderScale
// it was asked at.
@property(nonatomic, copy, nullable) void (^xScreenResized)(NSString *geometry, double renderScale);
// Whether the game follows the X screen's size, as the engine measures it (pinguin_screen_set_follow_handler): after
// each resize, and once a new program of the game has shown its first frames. nil stops watching.
@property(nonatomic, copy, nullable) void (^followHandler)(BOOL followed, int width, int height);
// A short line over the bottom of the game for a few seconds, above the loading line.
- (void)showNotice:(NSString *)text;

// The app's own standard error, and that of the libraries in it, goes to NativeHost.log beside the engine's logs.
// Call before UIApplicationMain.
+ (void)redirectHostErrors;
// iOS refuses GPU work from an app that is not in front and kills apps that use CPU in the background: guest threads
// and Vulkan submissions pause at safe points until the app is in front again.
+ (void)sceneWillResignActive;
+ (void)sceneDidBecomeActive;
@end

NS_ASSUME_NONNULL_END
