#import "MetalSessionController.h"
#import "Gamepad.h"
#import "PerformanceHUD.h"
#import "Screen.h"
#include "pinguin.h"
#include "RFB.h"
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <unistd.h>

static NSString *const HUDEnabledKey = @"performanceHUDEnabled";
static NSString *const HUDMetricsKey = @"performanceHUDMetrics";
static NSString *const FullScreenKey = @"fullScreen";
static NSString *const FullScreenInGameNote = @"At once. A game that stays cut needs its resolution set in its options, or a restart";
static const PerformanceHUDMetrics HUDDefaultMetrics =
    PerformanceHUDFPS | PerformanceHUDFrameInterval | PerformanceHUDMemory | PerformanceHUDMemoryGraph;
static const PerformanceHUDMetrics HUDFlags[] = {
    PerformanceHUDFPS, PerformanceHUDFrameInterval, PerformanceHUDFrameGraph, PerformanceHUDMemory,
    PerformanceHUDMemoryGraph, PerformanceHUDMemoryHeadroom, PerformanceHUDGPU, PerformanceHUDThermal,
};

static _Atomic unsigned frames_received;
// The X frame count at which a waiting game counts as shown (0: none waits). A game that draws with Vulkan or OpenGL
// sends no X frames while it loads; one drawing through X sends them at its frame rate.
static _Atomic unsigned x_frames_wanted;
static const unsigned XFramesShown = 10;
static const double NoticeSeconds = 6;

// A line over the bottom of the game: the loading line, or a notice.
static UILabel *LineLabel(void) {
    UILabel *label = [UILabel new];
    label.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 2;
    label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    label.layer.cornerRadius = 12;
    label.layer.masksToBounds = YES;
    label.hidden = YES;
    return label;
}

static __weak MetalSessionController *existing;

@interface MetalSessionController ()
- (void)gameShown:(unsigned)request from:(const char *)from;
- (void)xFramesCame;
@end

static void receive_frame(void *context, unsigned width, unsigned height, const uint8_t *bgra) {
    Screen *screen = (__bridge Screen *)context;
    static unsigned frames, shown, reported_frames, reported_shown;
    static double last;
    frames++;
    unsigned received = atomic_fetch_add(&frames_received, 1) + 1;
    unsigned wanted = atomic_load(&x_frames_wanted);
    if (wanted && received >= wanted && atomic_compare_exchange_strong(&x_frames_wanted, &wanted, 0)) {
        dispatch_async(dispatch_get_main_queue(), ^{ [existing xFramesCame]; });
    }
    // The RFB reader stays on one dispatch block until disconnect, so its Metal drawables are released per frame.
    @autoreleasepool {
        if ([screen showFrame:bgra width:width height:height]) shown++;
    }
    double now = CFAbsoluteTimeGetCurrent();
    if (frames == 1 || now - last >= 5) {
        double seconds = frames == 1 ? 1 : now - last;
        NSString *line = [NSString stringWithFormat:@"PINGUIN display: %.1f frames/s received, %.1f shown, %ux%u "
                                                    @"(%u received, %u shown in all)",
                                                    (frames - reported_frames) / seconds, (shown - reported_shown) / seconds,
                                                    width, height, frames, shown];
        reported_frames = frames;
        reported_shown = shown;
        last = now;
        void (^sink)(NSString *) = screen.log;
        if (sink) dispatch_async(dispatch_get_main_queue(), ^{ sink(line); });
    }
}

@implementation MetalSessionController {
    Screen *_screen;
    PerformanceHUD *_hud;
    UIButton *_menuButton;
    UIView *_status;
    UILabel *_statusLabel;
    UILabel *_loading;
    UILabel *_notice;
    unsigned _noticeShown;
    NSTimer *_stall;
    BOOL _running;
    BOOL _stopping;
    BOOL _gameOnScreen;
    void (^_shown)(void);
    unsigned _showRequest;
    CFTimeInterval _showAsked;
    NSArray<NSLayoutConstraint *> *_wholeDisplay;
    NSArray<NSLayoutConstraint *> *_betweenSides;
    __weak UIWindow *_geometryWindow;
    NSString *_geometry;  // the X screen's size, as last asked of the engine or the server
    BOOL _steamSession;   // the X server is the Steam session's (prepareSteamSession), not a test's
    double _renderScale;  // as GameResolution set it; 0 before
}

+ (MetalSessionController *)shared {
    static MetalSessionController *controller;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        controller = [MetalSessionController new];
        existing = controller;
    });
    return controller;
}

+ (PinguinEngine *)engine {
    static PinguinEngine *engine;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ engine = [PinguinEngine new]; });
    return engine;
}

- (instancetype)initWithNibName:(NSString *)nibName bundle:(NSBundle *)bundle {
    if (!(self = [super initWithNibName:nibName bundle:bundle])) return nil;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{HUDMetricsKey: @(HUDDefaultMetrics), FrameGenWideKey: @YES,
                                                            FrameGenHoldKey: @YES, FullScreenKey: @YES}];
    // Low input lag and the short screen queue cost a game nothing it would notice, so they are always on.
    [NSUserDefaults.standardUserDefaults removeObjectForKey:PinguinLowInputLagKey];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:PinguinShortScreenQueueKey];
    _screen = [Screen new];
    _screen.backgroundColor = UIColor.blackColor;
    _screen.userInteractionEnabled = YES;
    _screen.input = dispatch_queue_create("metaldeck.input", DISPATCH_QUEUE_SERIAL);
    ScreenInstall(_screen);
    return self;
}

- (BOOL)running { return _running; }

- (void)openAppMenu {
    if (_mode != MetalScreenGame) return;
    void (^handler)(void) = self.menuHandler;
    if (handler) handler();
}

+ (UIButton *)menuButton {
    // Dark glass like the app's menus, small so the game stays clear: a 36 point disc in a 44 point touch area.
    UIButtonConfiguration *menuConfig = [UIButtonConfiguration plainButtonConfiguration];
    menuConfig.image = [UIImage systemImageNamed:@"ellipsis"
                               withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15
                                                                                                 weight:UIImageSymbolWeightSemibold]];
    menuConfig.baseForegroundColor = [UIColor colorWithRed:0xd9 / 255.0 green:0xe0 / 255.0 blue:0xe9 / 255.0 alpha:1];
    menuConfig.contentInsets = NSDirectionalEdgeInsetsZero;
    UIBackgroundConfiguration *glass = [UIBackgroundConfiguration clearConfiguration];
    glass.backgroundColor = [UIColor colorWithRed:0x0b / 255.0 green:0x0f / 255.0 blue:0x18 / 255.0 alpha:0.62];
    glass.cornerRadius = 18;
    glass.strokeColor = [UIColor colorWithRed:0xb4 / 255.0 green:0xd6 / 255.0 blue:1 alpha:0.2];
    glass.strokeWidth = 1;
    glass.backgroundInsets = NSDirectionalEdgeInsetsMake(4, 4, 4, 4);
    menuConfig.background = glass;
    UIButton *button = [UIButton buttonWithConfiguration:menuConfig primaryAction:nil];
    button.accessibilityLabel = @"Menu";
    // Pressed it sinks and dims; with Reduce Motion it only dims.
    button.configurationUpdateHandler = ^(UIButton *button) {
        BOOL down = button.isHighlighted;
        BOOL calm = UIAccessibilityIsReduceMotionEnabled();
        [UIView animateWithDuration:0.14 delay:0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            button.transform = down && !calm ? CGAffineTransformMakeScale(0.9, 0.9) : CGAffineTransformIdentity;
            button.alpha = down ? 0.55 : 0.85;
        } completion:nil];
    };
    return button;
}

+ (void)placeMenuButton:(UIButton *)button inView:(UIView *)view {
    button.translatesAutoresizingMaskIntoConstraints = NO;
    // The disc 16 points down and 20 in from the screen's edges.
    [NSLayoutConstraint activateConstraints:@[
        [button.topAnchor constraintEqualToAnchor:view.topAnchor constant:12],
        [button.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-16],
        [button.widthAnchor constraintEqualToConstant:44],
        [button.heightAnchor constraintEqualToConstant:44],
    ]];
}

- (void)addControlsView:(UIView *)view {
    [self loadViewIfNeeded];
    view.frame = self.view.bounds;
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view insertSubview:view belowSubview:_menuButton];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    _hud = [[PerformanceHUD alloc] initWithSource:_screen];

    _menuButton = [MetalSessionController menuButton];
    [_menuButton addTarget:self action:@selector(openAppMenu) forControlEvents:UIControlEventPrimaryActionTriggered];

    _status = [UIView new];
    _status.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1];
    _status.layer.cornerRadius = 14;
    UIActivityIndicatorView *spinner =
        [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    spinner.color = UIColor.whiteColor;
    [spinner startAnimating];
    _statusLabel = [UILabel new];
    _statusLabel.textColor = UIColor.lightGrayColor;
    _statusLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    _statusLabel.numberOfLines = 3;
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    UIButtonConfiguration *stopConfig = [UIButtonConfiguration grayButtonConfiguration];
    stopConfig.title = @"Stop";
    UIButton *stop = [UIButton buttonWithConfiguration:stopConfig primaryAction:nil];
    [stop addTarget:self action:@selector(stop) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *statusStack = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, _statusLabel, stop]];
    statusStack.axis = UILayoutConstraintAxisVertical;
    statusStack.alignment = UIStackViewAlignmentCenter;
    statusStack.spacing = 12;
    statusStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_status addSubview:statusStack];

    _loading = LineLabel();
    _notice = LineLabel();
    UIStackView *lines = [[UIStackView alloc] initWithArrangedSubviews:@[_notice, _loading]];
    lines.axis = UILayoutConstraintAxisVertical;
    lines.alignment = UIStackViewAlignmentCenter;
    lines.spacing = 8;
    lines.userInteractionEnabled = NO;

    for (UIView *view in @[_screen, _hud, lines, _status, _menuButton]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:view];
    }
    UIView *all = self.view;
    UILayoutGuide *safe = all.safeAreaLayoutGuide;
    NSLayoutConstraint *hudWidth = [_hud.widthAnchor constraintEqualToConstant:206];
    hudWidth.priority = UILayoutPriorityDefaultHigh;
    // The whole display, past the safe area. Out of full screen, the full height between the safe area's sides, clear
    // of the rounded corners and the sensor housing; the X screen takes that shape (steamGeometryForWindow:).
    _wholeDisplay = @[
        [_screen.topAnchor constraintEqualToAnchor:all.topAnchor],
        [_screen.leadingAnchor constraintEqualToAnchor:all.leadingAnchor],
        [_screen.trailingAnchor constraintEqualToAnchor:all.trailingAnchor],
        [_screen.bottomAnchor constraintEqualToAnchor:all.bottomAnchor],
    ];
    _betweenSides = @[
        [_screen.topAnchor constraintEqualToAnchor:all.topAnchor],
        [_screen.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_screen.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_screen.bottomAnchor constraintEqualToAnchor:all.bottomAnchor],
    ];
    [NSLayoutConstraint activateConstraints:self.fullScreen ? _wholeDisplay : _betweenSides];
    [MetalSessionController placeMenuButton:_menuButton inView:all];
    [NSLayoutConstraint activateConstraints:@[
        [_hud.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_hud.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [_hud.trailingAnchor constraintLessThanOrEqualToAnchor:_menuButton.leadingAnchor constant:-8],
        hudWidth,
        [_status.centerXAnchor constraintEqualToAnchor:all.centerXAnchor],
        [_status.centerYAnchor constraintEqualToAnchor:all.centerYAnchor],
        [_status.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor multiplier:0.8],
        [statusStack.topAnchor constraintEqualToAnchor:_status.topAnchor constant:20],
        [statusStack.bottomAnchor constraintEqualToAnchor:_status.bottomAnchor constant:-20],
        [statusStack.leadingAnchor constraintEqualToAnchor:_status.leadingAnchor constant:24],
        [statusStack.trailingAnchor constraintEqualToAnchor:_status.trailingAnchor constant:-24],
        [_statusLabel.widthAnchor constraintLessThanOrEqualToConstant:520],
        [lines.centerXAnchor constraintEqualToAnchor:all.centerXAnchor],
        [lines.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [lines.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor multiplier:0.9],
        [_loading.heightAnchor constraintGreaterThanOrEqualToConstant:36],
        [_notice.heightAnchor constraintGreaterThanOrEqualToConstant:36],
    ]];
    _status.hidden = YES;
    [self updateMenu];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sceneActivated:)
                                               name:UISceneDidActivateNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sceneDeactivated:)
                                               name:UISceneWillDeactivateNotification object:nil];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }

- (void)startTestSession:(MetalSessionKind)kind {
    if (_running) {
        [self emit:@"A session is already running: stop it first."];
        return;
    }
    [self loadViewIfNeeded];
    _running = YES;
    _steamSession = NO;
    self.mode = MetalScreenTest;
    _statusLabel.text = @"Starting...";
    _status.hidden = NO;
    [self startSession:kind];
}

- (void)prepareSteamSession {
    [self loadViewIfNeeded];
    _running = YES;
    _steamSession = YES;
    _status.hidden = YES;
    [self updateMenu];
}

// A game that draws from the GPU leaves its last image in the screen's layer; the next game may not draw for a while.
- (void)prepareGameScreen {
    [_screen clear];
    if (PinguinFrameGeneration()) [self setUpFrameGeneration];
    else [self endGameScreen];
    _gameOnScreen = YES;
    [self updateMenu];
}

- (void)endGameScreen {
    _gameOnScreen = NO;
    _showRequest++;
    _shown = nil;
    atomic_store(&x_frames_wanted, 0);
    if (_screen.generating) [_screen generateFrames:NO screenRate:PinguinShownRate() cycle:NO];
    self.loadingText = nil;
    // A resize the X server did not answer in time under the game gets another try.
    [self fitXScreen];
    [self updateMenu];
}

- (void)setLoadingText:(NSString *)loadingText {
    _loadingText = [loadingText copy];
    _loading.text = _loadingText ? [NSString stringWithFormat:@"   %@   ", _loadingText] : nil;
    _loading.hidden = _loadingText == nil;
}

- (void)showNotice:(NSString *)text {
    unsigned shown = ++_noticeShown;
    _notice.text = [NSString stringWithFormat:@"   %@   ", text];
    if (_notice.hidden) {
        _notice.alpha = 0;
        _notice.hidden = NO;
    }
    [UIView animateWithDuration:0.25 animations:^{ self->_notice.alpha = 1; }];
    __weak MetalSessionController *weak = self;
    dispatch_time_t gone = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NoticeSeconds * NSEC_PER_SEC));
    dispatch_after(gone, dispatch_get_main_queue(), ^{
        MetalSessionController *strong = weak;
        if (!strong || shown != strong->_noticeShown) return;
        [UIView animateWithDuration:0.25 animations:^{ strong->_notice.alpha = 0; } completion:^(BOOL finished) {
            if (shown == strong->_noticeShown) strong->_notice.hidden = YES;
        }];
    });
}

- (void)setFollowHandler:(void (^)(BOOL, int, int))followHandler {
    _followHandler = [followHandler copy];
    if (!followHandler) {
        pinguin_screen_set_follow_handler(NULL);
        return;
    }
    __weak MetalSessionController *weak = self;
    pinguin_screen_set_follow_handler(^(bool followed, int width, int height) {
        void (^handler)(BOOL, int, int) = weak.followHandler;
        if (handler) handler(followed, width, height);
    });
}

- (uint64_t)gameFrames {
    return _screen.gpuFrames;
}

- (void)passTap:(UITouch *)touch event:(UIEvent *)event {
    NSSet<UITouch *> *touches = [NSSet setWithObject:touch];
    [_screen touchesBegan:touches withEvent:event];
    [_screen touchesEnded:touches withEvent:event];
}

- (CGSize)xScreenSize {
    return _screen.frameSize;
}

- (CGSize)shownScreenSize {
    return _screen.bounds.size;
}

- (uint64_t)xFrames {
    return atomic_load(&frames_received);
}

- (void)steamSessionEnded {
    [self endScreen];
    [_screen clear];
    _running = NO;
    _stopping = NO;
    [self updateMenu];
}

- (void)whenGameShowsWithin:(NSTimeInterval)limit ready:(void (^)(void))ready {
    unsigned request = ++_showRequest;
    _shown = [ready copy];
    _showAsked = CACurrentMediaTime();
    atomic_store(&x_frames_wanted, atomic_load(&frames_received) + XFramesShown);
    __weak MetalSessionController *weak = self;
    [_screen whenNextGPUFrame:^{ [weak gameShown:request from:"the GPU"]; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weak gameShown:request from:"nowhere, waited"];
    });
}

- (void)xFramesCame {
    [self gameShown:_showRequest from:"X"];
}

- (void)revealWaitingGame:(NSString *)from {
    [self gameShown:_showRequest from:from.UTF8String];
}

- (void)gameShown:(unsigned)request from:(const char *)from {
    if (request != _showRequest || !_shown) return;
    void (^ready)(void) = _shown;
    _shown = nil;
    atomic_store(&x_frames_wanted, 0);
    fprintf(stderr, "MetalDeck: the game's first image came from %s after %.1f s\n", from,
            CACurrentMediaTime() - _showAsked);
    if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"MDTraceLaunch"] boolValue])
        [self emit:[NSString stringWithFormat:@"MetalDeck: reveal trigger %s after %.1f s", from,
                                              CACurrentMediaTime() - _showAsked]];
    ready();
}

- (void)setMode:(MetalScreenMode)mode {
    _mode = mode;
    [self updateMenu];
}

- (void)setScreenShown:(BOOL)shown {
    _screenShown = shown;
    if (shown) {
        [self watchForStall];
    } else {
        [_stall invalidate];
        _stall = nil;
        [_screen resignFirstResponder];
        [_screen releaseTouch];
    }
    [self updateHUDVisibility];
}

- (void)emit:(NSString *)line {
    void (^handler)(NSString *) = self.lineHandler;
    if (handler) handler(line);
}

// A line from the session: to the home screen's log and, until the screen attaches, under the spinner. The failed-call
// trace (PINGUIN_NATIVE_TRACE_ERRORS) is mostly programs probing for features and stays in the session log.
- (void)show:(NSString *)line {
    if ([line rangeOfString:@") failed with -"].location != NSNotFound) return;
    [self emit:line];
    if (!_status.hidden) _statusLabel.text = [line stringByReplacingOccurrencesOfString:@"PINGUIN " withString:@""];
}

- (void)startSession:(MetalSessionKind)kind {
    PinguinEngine *engine = MetalSessionController.engine;
    [self watchForStall];
    __weak MetalSessionController *weak = self;
    void (^line)(NSString *) = ^(NSString *text) { [weak show:text]; };
    void (^attach)(int) = ^(int fd) { [weak attachScreen:fd]; };
    _gameOnScreen = YES;
    [self setUpFrameGeneration];
    [self updateMenu];
    switch (kind) {
    case MetalSessionMines: [engine startMinesWithLine:line attach:attach]; break;
    case MetalSessionGears: [engine startGearsWithLine:line attach:attach]; break;
    case MetalSessionCube: [engine startCubeWithLine:line attach:attach]; break;
    case MetalSessionX86Cube: [engine startX86CubeWithLine:line attach:attach]; break;
    case MetalSessionOpenGL: [engine startOpenGLWithLine:line attach:attach]; break;
    case MetalSessionDesktop: [engine startDesktopWithLine:line attach:attach]; break;
    }
}

// Frame generation while playing: the engine paces the game to the frames a second to show divided by the
// multiplier, and the screen makes the frames between.
- (void)setUpFrameGeneration {
    PinguinEngine *engine = MetalSessionController.engine;
    if (PinguinFrameGeneration()) {
        NSInteger shown = PinguinShownRate();
        NSInteger multiplier = PinguinFrameGenerationMultiplier(), factor = PinguinFactor(shown, multiplier);
        NSString *text = [_screen generateFrames:YES screenRate:shown cycle:NO]
            ? [NSString stringWithFormat:@"Frame generation %@, %@, for %ld frames shown a second: games draw %ld and "
                                         @"%ld %@ made between each two.",
                                         multiplier ? [NSString stringWithFormat:@"x%ld", (long)factor]
                                                    : @"auto (from x2)",
                                         GenerationTitles[PinguinFrameGenerationPreset()].lowercaseString, (long)shown,
                                         (long)PinguinGameRate(shown, factor), (long)(factor - 1),
                                         factor > 2 ? @"are" : @"is"]
            : @"Frame generation: its shaders do not build on this device; games draw at a fraction of the rate.";
        [self show:text];
        [engine record:text];
    }
}

// Steam's X screen: the display's pixels in landscape, all of them, or out of full screen the full height between the
// safe area's sides, then at renderScale. Games choose their resolution from it. The engine reads "renderScale" only
// for a screen it sizes itself.
- (NSString *)steamGeometryForWindow:(UIWindow *)window {
    _geometryWindow = window;
    _geometry = [self geometryForWindow:window];
    return _geometry;
}

- (NSString *)geometryForWindow:(UIWindow *)window {
    CGSize size = window.bounds.size;
    UIEdgeInsets insets = window.safeAreaInsets;
    BOOL landscape = size.width >= size.height;
    CGFloat longSide = MAX(size.width, size.height), shortSide = MIN(size.width, size.height);
    if (!self.fullScreen) longSide -= landscape ? insets.left + insets.right : insets.top + insets.bottom;
    CGFloat scale = window.windowScene.screen.nativeScale ?: 1;
    unsigned width = ((unsigned)lround(longSide * scale)) & ~7u, height = ((unsigned)lround(shortSide * scale)) & ~1u;
    CGSize render = PinguinRenderSizeAt(CGSizeMake(width, height), self.renderScale);
    return [NSString stringWithFormat:@"%ux%u", (unsigned)render.width, (unsigned)render.height];
}

- (NSString *)xScreenGeometry {
    UIWindow *window = _geometryWindow ?: self.view.window;
    return window ? [self geometryForWindow:window] : nil;
}

// Resizes run one after another: each is several requests to the server.
static dispatch_queue_t Resizes(void) {
    static dispatch_queue_t resizes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ resizes = dispatch_queue_create("MetalDeck.resize", DISPATCH_QUEUE_SERIAL); });
    return resizes;
}

- (void)afterResizes:(void (^)(void))then {
    dispatch_async(Resizes(), ^{ dispatch_async(dispatch_get_main_queue(), then); });
}

// Resizes the Steam session's running X screen to what full screen and renderScale ask for, when it has another size,
// under a running game too: every change of size comes through here.
- (void)fitXScreen {
    dispatch_queue_t resizes = Resizes();
    UIWindow *window = _geometryWindow ?: self.view.window;
    if (!_steamSession || !_screen.rfb || !window) return;
    NSString *geometry = [self geometryForWindow:window];
    if ([geometry isEqualToString:_geometry]) return;
    _geometry = geometry;
    NSArray<NSString *> *size = [geometry componentsSeparatedByString:@"x"];
    int width = size[0].intValue, height = size[1].intValue;
    double percent = self.renderScale;
    void (^log)(NSString *) = _screen.log;
    __weak MetalSessionController *weak = self;
    dispatch_async(resizes, ^{
        int status = pinguin_native_x11_resize(width, height);
        dispatch_async(dispatch_get_main_queue(), ^{
            MetalSessionController *strong = weak;
            if (strong && status && [strong->_geometry isEqualToString:geometry]) strong->_geometry = nil;
            if (log) log([NSString stringWithFormat:@"MetalDeck: X screen %@%@", geometry, status ? @" not set" : @""]);
            void (^resized)(NSString *, double) = strong.xScreenResized;
            if (!status && resized) resized(geometry, percent);
        });
    });
}

- (void)attachScreen:(int)fd {
    PinguinRFB *rfb = pinguin_rfb_new(fd);
    if (!rfb) {
        close(fd);
        [self show:@"PINGUIN FAIL display: out of memory"];
        return;
    }
    _screen.rfb = rfb;
    _status.hidden = YES;
    [self updateHUDVisibility];
    __weak MetalSessionController *weakSelf = self;
    _screen.log = ^(NSString *text) {
        MetalSessionController *strong = weakSelf;
        if (!strong) return;
        [strong show:text];
        [MetalSessionController.engine record:text];
    };
    Screen *screen = _screen;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char message[128] = "";
        pinguin_rfb_run(rfb, receive_frame, (__bridge void *)screen, message, sizeof(message));
        NSString *text = [NSString stringWithFormat:@"PINGUIN display closed: %s", message];
        // Input stops going to this connection before it is freed.
        dispatch_sync(dispatch_get_main_queue(), ^{
            MetalSessionController *strong = weakSelf;
            if (screen.rfb == rfb) {
                screen.rfb = NULL;
                [strong updateHUDVisibility];
                if (strong && strong->_running && strong->_mode == MetalScreenTest) {
                    strong->_status.hidden = NO;
                    strong->_statusLabel.text = @"The display closed.";
                }
            }
            [strong show:text];
        });
        dispatch_async(screen.input, ^{
            close(rfb->fd);
            pinguin_rfb_free(rfb);
        });
    });
    [self fitXScreen];
}

// A game redraws all the time: when the screen has not changed for 10 s after drawing for a while, the log gets what
// every thread is doing, once a session, so a freeze can be explained.
- (void)watchForStall {
    __block unsigned before = atomic_load(&frames_received), still = 0, drawn = 0;
    [_stall invalidate];
    _stall = [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *timer) {
        unsigned now = atomic_load(&frames_received);
        drawn += now - before;
        still = now == before && drawn > 300 ? still + 1 : 0;
        before = now;
        if (still != 2) return;
        [timer invalidate];
        [MetalSessionController.engine record:@"the screen has not changed for 10 s"];
        [MetalSessionController.engine dumpState];
    }];
}

- (void)stop {
    if (!_running || _stopping) return;
    _stopping = YES;
    [self endScreen];
    _status.hidden = NO;
    _statusLabel.text = @"Stopping the session...";
    [self show:@"Stopping the session..."];
    __weak MetalSessionController *weak = self;
    [MetalSessionController.engine stopWithDone:^{
        MetalSessionController *strong = weak;
        if (!strong) return;
        [strong->_screen clear];
        strong->_running = NO;
        strong->_stopping = NO;
        strong->_status.hidden = YES;
        [strong updateMenu];
        void (^ended)(void) = strong.endHandler;
        if (ended) ended();
    }];
}

- (void)endScreen {
    _gameOnScreen = NO;
    [_stall invalidate];
    _stall = nil;
    [_screen generateFrames:NO screenRate:0 cycle:NO];
    [_hud showMetrics:0];
    [_screen resignFirstResponder];
}

- (void)toggleKeyboard {
    if (_screen.isFirstResponder) [_screen resignFirstResponder];
    else [_screen becomeFirstResponder];
}

+ (NSArray<NSString *> *)hudMetricNames {
    return @[@"Displayed FPS", @"Frame time", @"Frame time graph (30 s)", @"RAM used",
             @"RAM graph (30 s)", @"Available RAM", @"GPU time per frame", @"Thermal state"];
}

- (BOOL)hudMetricEnabledAtIndex:(NSInteger)index {
    if ((NSUInteger)index >= sizeof(HUDFlags) / sizeof(*HUDFlags)) return NO;
    return ([NSUserDefaults.standardUserDefaults integerForKey:HUDMetricsKey] & HUDFlags[index]) != 0;
}

- (void)setHudMetricAtIndex:(NSInteger)index enabled:(BOOL)enabled {
    if ((NSUInteger)index >= sizeof(HUDFlags) / sizeof(*HUDFlags)) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    PerformanceHUDMetrics metrics = [defaults integerForKey:HUDMetricsKey];
    metrics = enabled ? metrics | HUDFlags[index] : metrics & ~HUDFlags[index];
    [defaults setInteger:metrics forKey:HUDMetricsKey];
    if (!metrics) [defaults setBool:NO forKey:HUDEnabledKey];
    [self updateMenu];
    [self updateHUDVisibility];
}

- (void)resetHudMetrics {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:HUDMetricsKey];
    [self updateMenu];
    [self updateHUDVisibility];
}

- (BOOL)hudShown {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return [defaults boolForKey:HUDEnabledKey] && [defaults integerForKey:HUDMetricsKey] != 0;
}

- (void)setHudShown:(BOOL)shown {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (shown && ![defaults integerForKey:HUDMetricsKey]) [defaults removeObjectForKey:HUDMetricsKey];
    [defaults setBool:shown forKey:HUDEnabledKey];
    [self updateMenu];
    [self updateHUDVisibility];
}

- (BOOL)fullScreen { return [NSUserDefaults.standardUserDefaults boolForKey:FullScreenKey]; }

- (void)setFullScreen:(BOOL)fullScreen {
    if (fullScreen == self.fullScreen) return;
    [NSUserDefaults.standardUserDefaults setBool:fullScreen forKey:FullScreenKey];
    if (self.isViewLoaded) {
        [NSLayoutConstraint deactivateConstraints:fullScreen ? _betweenSides : _wholeDisplay];
        [NSLayoutConstraint activateConstraints:fullScreen ? _wholeDisplay : _betweenSides];
        [UIView animateWithDuration:0.25 animations:^{ [self.view layoutIfNeeded]; }];
    }
    void (^log)(NSString *) = _screen.log;
    if (log) log(fullScreen ? @"MetalDeck: full screen on" : @"MetalDeck: full screen off");
    [self fitXScreen];
    [self updateMenu];
}

// Before GameResolution sets one, the general one, from the key the engine reads too.
- (double)renderScale {
    if (_renderScale) return _renderScale;
    double percent = [NSUserDefaults.standardUserDefaults doubleForKey:@"renderScale"];
    return percent >= 25 && percent <= 100 ? percent : 100;
}

- (void)setRenderScale:(double)percent {
    if (percent < 25 || percent > 100) return;
    _renderScale = percent;
    [self fitXScreen];
    [self updateMenu];
}

- (NSInteger)upscaler {
    NSInteger upscaler = [NSUserDefaults.standardUserDefaults integerForKey:@"upscaler"];
    return upscaler >= 0 && upscaler < Upscalers ? upscaler : UpscalerMetalFX;
}

- (void)setUpscaler:(NSInteger)upscaler {
    if (upscaler < 0 || upscaler >= Upscalers) return;
    [NSUserDefaults.standardUserDefaults setInteger:upscaler forKey:@"upscaler"];
    [_screen useUpscaler:(int)upscaler];
    [self updateMenu];
}

- (NSInteger)fastestRate {
    UIScreen *display = self.viewIfLoaded.window.windowScene.screen;
    return display.maximumFramesPerSecond > 0 ? display.maximumFramesPerSecond : 60;
}

- (NSInteger)frameLimit {
    NSInteger shown = PinguinShownRate();
    return shown < self.fastestRate ? shown : 0;
}

- (void)setFrameLimit:(NSInteger)limit {
    [NSUserDefaults.standardUserDefaults setInteger:limit forKey:@"maxFps"];
    [_screen useShownRate:PinguinShownRate()];
    [self updateMenu];
}

- (BOOL)generating { return _screen.generating; }

- (BOOL)gameOnScreen { return _gameOnScreen; }

- (NSInteger)generationMode {
    if (_screen.generating) return _screen.shownGeneration;
    return PinguinFrameGeneration() ? PinguinFrameGenerationPreset() : GenerationOff;
}

- (void)setGenerationMode:(NSInteger)mode {
    if (mode < 0 || mode >= GenerationModes) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setBool:mode != GenerationOff forKey:@"frameGeneration"];
    if (mode != GenerationOff) [defaults setInteger:mode forKey:PinguinFrameGenerationPresetKey];
    if (_gameOnScreen && (mode == GenerationOff) == _screen.generating) {
        if (mode == GenerationOff) {
            [_screen generateFrames:NO screenRate:PinguinShownRate() cycle:NO];
            NSString *text = @"Frame generation off: games draw at the frames shown a second.";
            [self show:text];
            [MetalSessionController.engine record:text];
        } else {
            [self setUpFrameGeneration];
        }
    }
    if (_screen.generating) _screen.shownGeneration = (int)mode;
    [self updateMenu];
}

- (NSInteger)multiplier { return _screen.generating ? _screen.multiplier : PinguinFrameGenerationMultiplier(); }

- (NSInteger)autoFactor { return _screen.factor; }

- (BOOL)multiplierFits:(NSInteger)multiplier {
    return multiplier == 0 || PinguinFactor(PinguinShownRate(), multiplier) >= multiplier;
}

- (void)setMultiplier:(NSInteger)multiplier {
    if (multiplier != 0 && (multiplier < 2 || multiplier > 4)) return;
    [NSUserDefaults.standardUserDefaults setInteger:multiplier forKey:PinguinFrameGenerationMultiplierKey];
    [_screen useMultiplier:(int)multiplier];
    [self updateMenu];
}

+ (NSArray<NSString *> *)upscalerNames { return [NSArray arrayWithObjects:ScaleNames count:Upscalers]; }

+ (NSArray<NSString *> *)upscalerNotes { return [NSArray arrayWithObjects:ScaleNotes count:Upscalers]; }

+ (NSArray<NSString *> *)generationNames { return [NSArray arrayWithObjects:GenerationTitles count:GenerationModes]; }

+ (NSInteger)generationOff { return GenerationOff; }

- (void)updateHUDVisibility {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL active = _running && _screenShown && _screen.rfb &&
                  self.view.window.windowScene.activationState == UISceneActivationStateForegroundActive;
    [_hud showMetrics:active && [defaults boolForKey:HUDEnabledKey] ? [defaults integerForKey:HUDMetricsKey] : 0];
}

- (void)sceneActivated:(NSNotification *)notification {
    if (notification.object == self.view.window.windowScene) [self updateHUDVisibility];
}

- (void)sceneDeactivated:(NSNotification *)notification {
    if (notification.object == self.view.window.windowScene) {
        [_hud showMetrics:0];
        [_screen releaseTouch];
    }
}

// Over a game the button opens the app's menu (menuHandler), whose quick settings hold the settings. A test session has
// no such menu: its button shows this one. Either way the home's quick access is told.
- (void)updateMenu {
    _menuButton.showsMenuAsPrimaryAction = _mode != MetalScreenGame;
    _menuButton.menu = _mode == MetalScreenGame ? nil : [self sessionMenu];
    void (^changed)(void) = self.settingsChanged;
    if (changed) changed();
}

// A test session's menu: keyboard, the HUD and what it shows, frame generation, the frame limit, scaling, the full
// screen, the guest's state and stop.
- (UIMenu *)sessionMenu {
    __weak MetalSessionController *weak = self;
    Screen *screen = _screen;
    UIAction *keyboard = [UIAction actionWithTitle:@"Keyboard" image:[UIImage systemImageNamed:@"keyboard"] identifier:nil
                                           handler:^(UIAction *action) { [weak toggleKeyboard]; }];

    UIAction *toggle = [UIAction actionWithTitle:@"Show HUD" image:nil identifier:nil handler:^(UIAction *action) {
        [weak setHudShown:!weak.hudShown];
    }];
    toggle.state = self.hudShown ? UIMenuElementStateOn : UIMenuElementStateOff;
    NSArray<NSString *> *titles = MetalSessionController.hudMetricNames;
    NSMutableArray<UIMenuElement *> *metricActions = [NSMutableArray arrayWithObject:toggle];
    for (NSUInteger index = 0; index < titles.count; index++) {
        UIAction *metric = [UIAction actionWithTitle:titles[index] image:nil identifier:nil handler:^(UIAction *action) {
            [weak setHudMetricAtIndex:index enabled:![weak hudMetricEnabledAtIndex:index]];
        }];
        metric.state = [self hudMetricEnabledAtIndex:index] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [metricActions addObject:metric];
    }
    UIMenu *hud = [UIMenu menuWithTitle:@"Performance HUD" image:[UIImage systemImageNamed:@"speedometer"]
                             identifier:nil options:0 children:metricActions];

    NSInteger shownMode = self.generationMode, chosenMultiplier = self.multiplier;
    static const int ModeOrder[] = {GenerationOff, GenerationPerformance, GenerationBalanced, GenerationQuality};
    NSMutableArray<UIMenuElement *> *modes = [NSMutableArray array];
    for (int i = 0; i < GenerationModes; i++) {
        int mode = ModeOrder[i];
        UIAction *preset = [UIAction actionWithTitle:GenerationTitles[mode] image:nil identifier:nil
                                             handler:^(UIAction *action) { [weak setGenerationMode:mode]; }];
        preset.state = shownMode == mode ? UIMenuElementStateOn : UIMenuElementStateOff;
        [modes addObject:preset];
    }
    static const int MultiplierChoices[] = {2, 3, 4, 0};
    NSMutableArray<UIMenuElement *> *multipliers = [NSMutableArray array];
    for (int i = 0; i < 4; i++) {
        int multiplier = MultiplierChoices[i];
        NSString *title = multiplier ? [NSString stringWithFormat:@"x%d", multiplier]
                        : screen.generating && chosenMultiplier == 0 ? [NSString stringWithFormat:@"Auto (now x%d)", screen.factor]
                                                                     : @"Auto";
        UIAction *choice = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *action) {
            [weak setMultiplier:multiplier];
        }];
        choice.state = chosenMultiplier == multiplier ? UIMenuElementStateOn : UIMenuElementStateOff;
        if (shownMode == GenerationOff || ![self multiplierFits:multiplier]) choice.attributes = UIMenuElementAttributesDisabled;
        [multipliers addObject:choice];
    }
    NSMutableArray<UIMenuElement *> *made = [NSMutableArray arrayWithArray:modes];
    [made addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline
                                 children:multipliers]];
    UIMenu *frames = [UIMenu menuWithTitle:@"Frame generation" image:[UIImage systemImageNamed:@"square.stack"]
                                identifier:nil options:0 children:made];
    frames.subtitle = screen.generating || _gameOnScreen ? @"At once"
                    : _mode == MetalScreenTest ? @"From the next session started" : @"From the next game started";

    NSInteger fastest = self.fastestRate, limit = self.frameLimit;
    NSMutableArray<UIMenuElement *> *limits = [NSMutableArray array];
    for (NSNumber *choice in @[@0, @80, @60, @30]) {
        NSInteger rate = choice.integerValue;
        if (rate && rate >= fastest) continue;
        NSString *title = rate ? [NSString stringWithFormat:@"%ld", (long)rate]
                               : [NSString stringWithFormat:@"Screen's highest (%ld)", (long)fastest];
        UIAction *item = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *action) {
            [weak setFrameLimit:rate];
        }];
        item.state = limit == rate ? UIMenuElementStateOn : UIMenuElementStateOff;
        [limits addObject:item];
    }
    UIMenu *limitMenu = [UIMenu menuWithTitle:@"Frame limit" image:[UIImage systemImageNamed:@"gauge.with.dots.needle.67percent"]
                                   identifier:nil options:0 children:limits];
    limitMenu.subtitle = @"Frames shown a second, at once";

    NSInteger upscaler = self.upscaler;
    NSMutableArray<UIMenuElement *> *scales = [NSMutableArray array];
    for (int i = 0; i < Upscalers; i++) {
        UIAction *item = [UIAction actionWithTitle:ScaleNames[i] image:nil identifier:nil handler:^(UIAction *action) {
            [weak setUpscaler:i];
        }];
        item.subtitle = ScaleNotes[i];
        item.state = upscaler == i ? UIMenuElementStateOn : UIMenuElementStateOff;
        [scales addObject:item];
    }
    UIMenu *scale = [UIMenu menuWithTitle:@"Scale" image:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"]
                               identifier:nil options:0 children:scales];
    scale.subtitle = ScaleNames[upscaler];

    UIAction *whole = [UIAction actionWithTitle:@"Full screen" image:[UIImage systemImageNamed:@"aspectratio"]
                                     identifier:nil handler:^(UIAction *action) {
        [weak setFullScreen:!weak.fullScreen];
    }];
    whole.subtitle = _gameOnScreen ? FullScreenInGameNote : @"The whole display, rounded corners included";
    whole.state = self.fullScreen ? UIMenuElementStateOn : UIMenuElementStateOff;

    UIAction *dump = [UIAction actionWithTitle:@"Log guest state" image:[UIImage systemImageNamed:@"doc.text.magnifyingglass"]
                                    identifier:nil handler:^(UIAction *action) {
        [weak show:@"PINGUIN dumping guest processes"];
        [MetalSessionController.engine dumpState];
    }];
    UIAction *leave = [UIAction actionWithTitle:@"Stop session" image:[UIImage systemImageNamed:@"stop.fill"] identifier:nil
                                        handler:^(UIAction *action) { [weak stop]; }];
    leave.attributes = UIMenuElementAttributesDestructive;
    UIMenu *end = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline
                               children:@[dump, leave]];
    return [UIMenu menuWithTitle:@"" children:@[ keyboard, hud, frames, limitMenu, scale, whole, end ]];
}

+ (void)sceneWillResignActive {
    fprintf(stderr, "MetalDeck: not in front, guest paused, at %.1f s\n", CACurrentMediaTime());
    pinguin_gamepad_release();
    pinguin_native_set_paused(1);
}

+ (void)sceneDidBecomeActive {
    fprintf(stderr, "MetalDeck: in front, guest resumed, at %.1f s\n", CACurrentMediaTime());
    pinguin_native_set_paused(0);
    [existing updateHUDVisibility];
}

// Written straight to the file, so it is there after a crash. The previous run's file is kept as NativeHost.1.log.
+ (void)redirectHostErrors {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    NSString *dir = [support URLByAppendingPathComponent:@"Pinguin" isDirectory:YES].path;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path = [dir stringByAppendingPathComponent:@"NativeHost.log"];
    rename(path.fileSystemRepresentation,
           [dir stringByAppendingPathComponent:@"NativeHost.1.log"].fileSystemRepresentation);
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    dup2(fd, STDERR_FILENO);
    close(fd);
    setvbuf(stderr, NULL, _IONBF, 0);
}

@end
