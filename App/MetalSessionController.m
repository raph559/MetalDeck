#import "MetalSessionController.h"
#import "Gamepad.h"
#import "PerformanceHUD.h"
#import "Screen.h"
#include "pinguin.h"
#include "RFB.h"
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

static NSString *const HUDEnabledKey = @"performanceHUDEnabled";
static NSString *const HUDMetricsKey = @"performanceHUDMetrics";
static const PerformanceHUDMetrics HUDDefaultMetrics =
    PerformanceHUDFPS | PerformanceHUDFrameInterval | PerformanceHUDMemory | PerformanceHUDMemoryGraph;

static _Atomic unsigned frames_received;
static __weak MetalSessionController *existing;

static void receive_frame(void *context, unsigned width, unsigned height, const uint8_t *bgra) {
    Screen *screen = (__bridge Screen *)context;
    static unsigned frames, shown, reported_frames, reported_shown;
    static double last;
    frames++;
    atomic_fetch_add(&frames_received, 1);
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
    NSTimer *_stall;
    BOOL _running;
    BOOL _stopping;
    BOOL _steam;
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
                                                            FrameGenHoldKey: @YES}];
    _screen = [Screen new];
    _screen.backgroundColor = UIColor.blackColor;
    _screen.userInteractionEnabled = YES;
    _screen.input = dispatch_queue_create("metaldeck.input", DISPATCH_QUEUE_SERIAL);
    ScreenInstall(_screen);
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    return self;
}

- (BOOL)running { return _running; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    _hud = [[PerformanceHUD alloc] initWithSource:_screen];

    UIButtonConfiguration *menuConfig = [UIButtonConfiguration grayButtonConfiguration];
    menuConfig.image = [UIImage systemImageNamed:@"ellipsis"];
    menuConfig.baseForegroundColor = UIColor.whiteColor;
    menuConfig.baseBackgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    _menuButton = [UIButton buttonWithConfiguration:menuConfig primaryAction:nil];
    _menuButton.showsMenuAsPrimaryAction = YES;
    _menuButton.accessibilityLabel = @"Session menu";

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

    for (UIView *view in @[_screen, _hud, _status, _menuButton]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:view];
    }
    UIView *all = self.view;
    UILayoutGuide *safe = all.safeAreaLayoutGuide;
    NSLayoutConstraint *hudWidth = [_hud.widthAnchor constraintEqualToConstant:206];
    hudWidth.priority = UILayoutPriorityDefaultHigh;
    // The whole display, past the safe area: the X screen has the display's shape and size.
    [NSLayoutConstraint activateConstraints:@[
        [_screen.topAnchor constraintEqualToAnchor:all.topAnchor],
        [_screen.leadingAnchor constraintEqualToAnchor:all.leadingAnchor],
        [_screen.trailingAnchor constraintEqualToAnchor:all.trailingAnchor],
        [_screen.bottomAnchor constraintEqualToAnchor:all.bottomAnchor],
        [_hud.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_hud.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [_hud.trailingAnchor constraintLessThanOrEqualToAnchor:_menuButton.leadingAnchor constant:-8],
        hudWidth,
        [_menuButton.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4],
        [_menuButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-4],
        [_menuButton.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        [_menuButton.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [_status.centerXAnchor constraintEqualToAnchor:all.centerXAnchor],
        [_status.centerYAnchor constraintEqualToAnchor:all.centerYAnchor],
        [_status.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor multiplier:0.8],
        [statusStack.topAnchor constraintEqualToAnchor:_status.topAnchor constant:20],
        [statusStack.bottomAnchor constraintEqualToAnchor:_status.bottomAnchor constant:-20],
        [statusStack.leadingAnchor constraintEqualToAnchor:_status.leadingAnchor constant:24],
        [statusStack.trailingAnchor constraintEqualToAnchor:_status.trailingAnchor constant:-24],
        [_statusLabel.widthAnchor constraintLessThanOrEqualToConstant:520],
    ]];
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

- (void)presentSession:(MetalSessionKind)kind from:(UIViewController *)presenter {
    if (_running) {
        [self emit:@"A session is already running: stop it first."];
        return;
    }
    [self loadViewIfNeeded];
    _running = YES;
    _statusLabel.text = @"Starting...";
    _status.hidden = NO;
    // Steam's screen size is taken from the window, so the session starts once the controller is on screen.
    __weak MetalSessionController *weak = self;
    [presenter presentViewController:self animated:YES completion:^{ [weak startSession:kind]; }];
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
    _steam = kind == MetalSessionSteam || kind == MetalSessionSteamDeck || kind == MetalSessionSteamDeckCPU ||
             kind == MetalSessionSteamHidden;
    engine.steamSignInChanged = ^(BOOL signedIn) {
        [weak show:signedIn ? @"MetalDeck: Steam signed in" : @"MetalDeck: Steam not signed in"];
    };
    // Frame generation while playing: the engine paces the game to the frames a second to show divided by the
    // multiplier, and the screen makes the frames between.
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
    [self updateMenu];
    switch (kind) {
    case MetalSessionSteam:
    case MetalSessionSteamDeck:
    case MetalSessionSteamDeckCPU:
    case MetalSessionSteamHidden:
        // The Deck interface keeps the Deck's 800 lines, widened to the whole display; the desktop one is 600 high.
        engine.steamDeckInterface = kind == MetalSessionSteamDeck || kind == MetalSessionSteamDeckCPU;
        engine.steamWebHelperGPU = kind == MetalSessionSteamDeck;
        engine.steamArguments = kind == MetalSessionSteamHidden ? @[ @"-silent" ] : nil;
        engine.steamWebHelperFlags = kind == MetalSessionSteamHidden ? @[ @"--enable-low-end-device-mode" ] : nil;
        engine.steamWebHelperOff = NO;
        // The web helper signs Steam in, then the engine ends it; games start through the engine.
        engine.steamWebHelperUntilSignedIn = kind == MetalSessionSteamHidden;
        // Test: with no client yet, the engine must refuse the URL.
        [engine record:[NSString stringWithFormat:@"MetalDeck: steam://open/main before Steam starts: %@",
                                                  [engine openSteamURL:@"steam://open/main"] ? @"handed" : @"refused"]];
        engine.steamGeometry = [self steamGeometryWithHeight:engine.steamDeckInterface ? 800 : 600
                                                wholeDisplay:engine.steamDeckInterface];
        [engine startSteamWithLine:line attach:attach];
        break;
    case MetalSessionMines: [engine startMinesWithLine:line attach:attach]; break;
    case MetalSessionGears: [engine startGearsWithLine:line attach:attach]; break;
    case MetalSessionCube: [engine startCubeWithLine:line attach:attach]; break;
    case MetalSessionX86Cube: [engine startX86CubeWithLine:line attach:attach]; break;
    case MetalSessionOpenGL: [engine startOpenGLWithLine:line attach:attach]; break;
    case MetalSessionDesktop: [engine startDesktopWithLine:line attach:attach]; break;
    }
}

// Steam's X screen in the display's landscape shape: the whole display for the Deck interface, the safe area for the
// desktop one, whose windows must stay clear of the camera housing. 600 lines is the desktop client's minimum height.
- (NSString *)steamGeometryWithHeight:(unsigned)height wholeDisplay:(BOOL)whole {
    CGSize size = self.view.window.bounds.size;
    UIEdgeInsets insets = whole ? UIEdgeInsetsZero : self.view.window.safeAreaInsets;
    CGFloat longSide = MAX(size.width, size.height), shortSide = MIN(size.width, size.height);
    CGFloat side = MAX(insets.top, MAX(insets.left, insets.right)), bottom = whole ? 0 : 21;
    CGFloat aspect = shortSide > bottom ? (longSide - 2 * side) / (shortSide - bottom) : 1.6;
    unsigned width = ((unsigned)(height * aspect + 4)) & ~7u;
    return [NSString stringWithFormat:@"%ux%u", MIN(MAX(width, height * 8 / 5), height * 8 / 3), height];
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
                if (strong && strong->_running) {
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
    [_stall invalidate];
    _stall = nil;
    [_screen generateFrames:NO screenRate:0 cycle:NO];
    [_hud showMetrics:0];
    [_screen resignFirstResponder];
    _status.hidden = NO;
    PinguinEngine *engine = MetalSessionController.engine;
    __weak MetalSessionController *weak = self;
    if (_steam && engine.steamGameRunning) {
        _statusLabel.text = @"Closing the game...";
        [self show:@"Closing the game..."];
        if ([engine stopSteamGameWithDone:^(BOOL ended) { [weak quitSteam]; }]) return;
    }
    [self quitSteam];
}

// A Steam client ended any other way starts next time with an update check.
- (void)quitSteam {
    PinguinEngine *engine = MetalSessionController.engine;
    if (_steam && engine.steamClientRunning) {
        _statusLabel.text = @"Quitting Steam...";
        [self show:@"Quitting Steam..."];
        __weak MetalSessionController *weak = self;
        [engine shutdownSteamWaiting:8 done:^(BOOL exited) { [weak stopEngine]; }];
        return;
    }
    [self stopEngine];
}

- (void)stopEngine {
    _statusLabel.text = @"Stopping the session...";
    [self show:@"Stopping the session..."];
    __weak MetalSessionController *weak = self;
    [MetalSessionController.engine stopWithDone:^{
        MetalSessionController *strong = weak;
        if (!strong) return;
        [strong->_screen clear];
        [strong dismissViewControllerAnimated:YES completion:^{
            MetalSessionController *view = weak;
            if (!view) return;
            view->_running = NO;
            view->_stopping = NO;
            [view updateMenu];
            void (^ended)(void) = view.endHandler;
            if (ended) ended();
        }];
    }];
}

- (void)toggleKeyboard {
    if (_screen.isFirstResponder) [_screen resignFirstResponder];
    else [_screen becomeFirstResponder];
}

- (void)updateHUDVisibility {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL active = _running && _screen.rfb &&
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

// The session menu: keyboard, the HUD and what it shows, frame generation, scaling, input lag, and stop.
- (void)updateMenu {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    __weak MetalSessionController *weak = self;
    Screen *screen = _screen;
    UIAction *keyboard = [UIAction actionWithTitle:@"Keyboard" image:[UIImage systemImageNamed:@"keyboard"] identifier:nil
                                           handler:^(UIAction *action) { [weak toggleKeyboard]; }];

    UIAction *toggle = [UIAction actionWithTitle:@"Show HUD" image:nil identifier:nil handler:^(UIAction *action) {
        [defaults setBool:![defaults boolForKey:HUDEnabledKey] forKey:HUDEnabledKey];
        [weak updateMenu];
        [weak updateHUDVisibility];
    }];
    toggle.state = [defaults boolForKey:HUDEnabledKey] ? UIMenuElementStateOn : UIMenuElementStateOff;
    static NSString *const titles[] = {
        @"Displayed FPS", @"Frame interval", @"Frame interval graph (30 s)", @"Process RAM",
        @"RAM graph (30 s)", @"RAM headroom", @"GPU busy time per displayed frame", @"Thermal state",
    };
    static const PerformanceHUDMetrics flags[] = {
        PerformanceHUDFPS, PerformanceHUDFrameInterval, PerformanceHUDFrameGraph, PerformanceHUDMemory,
        PerformanceHUDMemoryGraph, PerformanceHUDMemoryHeadroom, PerformanceHUDGPU, PerformanceHUDThermal,
    };
    PerformanceHUDMetrics metrics = [defaults integerForKey:HUDMetricsKey];
    NSMutableArray<UIMenuElement *> *metricActions = [NSMutableArray arrayWithObject:toggle];
    for (NSUInteger index = 0; index < sizeof(flags) / sizeof(*flags); index++) {
        PerformanceHUDMetrics flag = flags[index];
        UIAction *metric = [UIAction actionWithTitle:titles[index] image:nil identifier:nil handler:^(UIAction *action) {
            [defaults setInteger:[defaults integerForKey:HUDMetricsKey] ^ flag forKey:HUDMetricsKey];
            [weak updateMenu];
            [weak updateHUDVisibility];
        }];
        metric.state = metrics & flag ? UIMenuElementStateOn : UIMenuElementStateOff;
        [metricActions addObject:metric];
    }
    UIMenu *hud = [UIMenu menuWithTitle:@"Performance HUD" image:[UIImage systemImageNamed:@"speedometer"]
                             identifier:nil options:0 children:metricActions];

    UIAction *lowLag = [UIAction actionWithTitle:@"Low input lag" image:nil identifier:nil handler:^(UIAction *action) {
        [defaults setBool:!PinguinLowInputLag() forKey:PinguinLowInputLagKey];
        [weak updateMenu];
    }];
    lowLag.subtitle = @"The game waits for its turn before it reads input. From the next game started";
    lowLag.state = PinguinLowInputLag() ? UIMenuElementStateOn : UIMenuElementStateOff;
    UIAction *shortQueue = [UIAction actionWithTitle:@"Short screen queue" image:nil identifier:nil
                                             handler:^(UIAction *action) {
        BOOL on = !PinguinShortScreenQueue();
        [defaults setBool:on forKey:PinguinShortScreenQueueKey];
        [screen useShortQueue:on];
        [weak updateMenu];
    }];
    shortQueue.subtitle = @"At most one frame waits for the screen ahead of the game's next";
    shortQueue.state = PinguinShortScreenQueue() ? UIMenuElementStateOn : UIMenuElementStateOff;

    UIAction *generation = [UIAction actionWithTitle:@"Frame generation" image:nil identifier:nil
                                             handler:^(UIAction *action) {
        [defaults setBool:!PinguinFrameGeneration() forKey:@"frameGeneration"];
        [weak updateMenu];
    }];
    generation.subtitle = @"From the next session started";
    generation.state = PinguinFrameGeneration() ? UIMenuElementStateOn : UIMenuElementStateOff;
    NSMutableArray<UIMenuElement *> *made = [NSMutableArray arrayWithObject:generation];
    for (int mode = 0; mode < GenerationModes; mode++) {
        UIAction *preset = [UIAction actionWithTitle:GenerationTitles[mode] image:nil identifier:nil
                                             handler:^(UIAction *action) {
            screen.shownGeneration = mode;
            if (mode != GenerationOff) [defaults setInteger:mode forKey:PinguinFrameGenerationPresetKey];
            [weak updateMenu];
        }];
        preset.state = screen.generating && screen.shownGeneration == mode ? UIMenuElementStateOn : UIMenuElementStateOff;
        if (!screen.generating) preset.attributes = UIMenuElementAttributesDisabled;
        [made addObject:preset];
    }
    NSInteger shown = PinguinShownRate();
    static const int MultiplierChoices[] = {2, 3, 4, 0};
    NSMutableArray<UIMenuElement *> *multipliers = [NSMutableArray array];
    for (int i = 0; i < 4; i++) {
        int multiplier = MultiplierChoices[i];
        NSString *title = multiplier ? [NSString stringWithFormat:@"x%d", multiplier]
                        : screen.generating && screen.multiplier == 0 ? [NSString stringWithFormat:@"Auto (now x%d)", screen.factor]
                                                                      : @"Auto";
        UIAction *choice = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *action) {
            [defaults setInteger:multiplier forKey:PinguinFrameGenerationMultiplierKey];
            [screen useMultiplier:multiplier];
            [weak updateMenu];
        }];
        choice.state = screen.generating && screen.multiplier == multiplier ? UIMenuElementStateOn : UIMenuElementStateOff;
        if (!screen.generating || (multiplier && PinguinFactor(shown, multiplier) < multiplier))
            choice.attributes = UIMenuElementAttributesDisabled;
        [multipliers addObject:choice];
    }
    [made addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline
                                 children:multipliers]];
    UIMenu *frames = [UIMenu menuWithTitle:@"Made frames" image:[UIImage systemImageNamed:@"square.stack"]
                                identifier:nil options:0 children:made];

    NSInteger upscaler = [defaults integerForKey:@"upscaler"];
    if (upscaler < 0 || upscaler >= Upscalers) upscaler = UpscalerMetalFX;
    NSMutableArray<UIMenuElement *> *scales = [NSMutableArray array];
    for (int i = 0; i < Upscalers; i++) {
        UIAction *item = [UIAction actionWithTitle:ScaleNames[i] image:nil identifier:nil handler:^(UIAction *action) {
            [defaults setInteger:i forKey:@"upscaler"];
            [screen useUpscaler:i];
            [weak updateMenu];
        }];
        item.subtitle = ScaleNotes[i];
        item.state = upscaler == i ? UIMenuElementStateOn : UIMenuElementStateOff;
        [scales addObject:item];
    }
    UIMenu *scale = [UIMenu menuWithTitle:@"Scale" image:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"]
                               identifier:nil options:0 children:scales];
    scale.subtitle = ScaleNames[upscaler];

    UIAction *dump = [UIAction actionWithTitle:@"Log guest state" image:[UIImage systemImageNamed:@"doc.text.magnifyingglass"]
                                    identifier:nil handler:^(UIAction *action) {
        [weak show:@"PINGUIN dumping guest processes"];
        [MetalSessionController.engine dumpState];
    }];
    NSMutableArray<UIMenuElement *> *steamActions = [NSMutableArray array];
    // Test: commands handed to the running Steam client, as the native home screen will send them.
    NSArray<NSArray<NSString *> *> *commands = @[
        @[ @"Show Steam window", @"" ], @[ @"Steam main window", @"steam://open/main" ],
        @[ @"Steam Big Picture", @"steam://open/bigpicture" ], @[ @"Play Upload Labs", @"steam://rungameid/3606890" ],
        @[ @"Upload Labs, OpenGL option", @"steam://launch/3606890/Option1" ],
        @[ @"Upload Labs, default option", @"steam://launch/3606890/Default" ],
        @[ @"Upload Labs, no option type", @"steam://launch/3606890/None" ],
        @[ @"Install Doki Doki Literature Club", @"steam://install/698780" ]
    ];
    for (NSArray<NSString *> *command in commands) {
        NSString *url = command[1];
        UIAction *item = [UIAction actionWithTitle:command[0] image:nil identifier:nil handler:^(UIAction *action) {
            PinguinEngine *engine = MetalSessionController.engine;
            BOOL handed = url.length ? [engine openSteamURL:url] : [engine showSteamWindow];
            NSString *text = [NSString stringWithFormat:@"MetalDeck: %@ %@", url.length ? url : @"show window",
                                                        handed ? @"handed to Steam" : @"refused"];
            [engine record:text];
            [weak show:text];
        }];
        if (url.length) item.subtitle = url;
        [steamActions addObject:item];
    }
    UIAction *helper = [UIAction actionWithTitle:@"Stop Steam's web helper" image:nil identifier:nil
                                         handler:^(UIAction *action) {
        PinguinEngine *engine = MetalSessionController.engine;
        NSString *text = [NSString stringWithFormat:@"MetalDeck: stopped %d web helper processes", [engine stopSteamWebHelper]];
        [engine record:text];
        [weak show:text];
    }];
    helper.subtitle = @"Once Steam is signed in; the client keeps running without its interface";
    [steamActions insertObject:helper atIndex:0];
    UIAction *launch = [UIAction actionWithTitle:@"Start Upload Labs (engine)" image:nil identifier:nil
                                         handler:^(UIAction *action) {
        PinguinEngine *engine = MetalSessionController.engine;
        BOOL started = [engine launchSteamGame:3606890 installDir:@"Upload Labs" executable:@"Upload Labs.x86_64"
                                     arguments:nil directory:nil exit:^(int status) {
            NSString *text = status == -1 ? @"MetalDeck: Upload Labs did not start"
                           : WIFEXITED(status) ? [NSString stringWithFormat:@"MetalDeck: Upload Labs exited with %d", WEXITSTATUS(status)]
                                               : [NSString stringWithFormat:@"MetalDeck: Upload Labs ended by signal %d", WTERMSIG(status)];
            [engine record:text];
            [weak show:text];
        }];
        NSString *text = started ? @"MetalDeck: Upload Labs starting" : @"MetalDeck: Upload Labs refused";
        [engine record:text];
        [weak show:text];
    }];
    launch.subtitle = @"Started by the engine, next to the signed-in client";
    [steamActions insertObject:launch atIndex:1];
    UIAction *close = [UIAction actionWithTitle:@"Close the game (engine)" image:nil identifier:nil
                                        handler:^(UIAction *action) {
        PinguinEngine *engine = MetalSessionController.engine;
        CFAbsoluteTime asked = CFAbsoluteTimeGetCurrent();
        BOOL closing = [engine stopSteamGameWithDone:^(BOOL ended) {
            NSString *text = [NSString stringWithFormat:@"MetalDeck: game %@ after %.1f s", ended ? @"closed" : @"still runs",
                                                        CFAbsoluteTimeGetCurrent() - asked];
            [engine record:text];
            [weak show:text];
        }];
        if (!closing) [weak show:@"MetalDeck: no game runs"];
    }];
    [steamActions insertObject:close atIndex:2];
    UIAction *quit = [UIAction actionWithTitle:@"Shut Steam down" image:nil identifier:nil handler:^(UIAction *action) {
        PinguinEngine *engine = MetalSessionController.engine;
        NSString *text = [NSString stringWithFormat:@"MetalDeck: steam -shutdown %@",
                                                    [engine shutdownSteam] ? @"handed to Steam" : @"refused"];
        [engine record:text];
        [weak show:text];
    }];
    quit.subtitle = @"Quits the client cleanly, as steam -shutdown does";
    [steamActions addObject:quit];
    UIMenu *steam = [UIMenu menuWithTitle:@"Steam commands (test)" image:[UIImage systemImageNamed:@"paperplane"]
                               identifier:nil options:0 children:steamActions];
    UIAction *stop = [UIAction actionWithTitle:@"Stop session" image:[UIImage systemImageNamed:@"stop.fill"] identifier:nil
                                       handler:^(UIAction *action) { [weak stop]; }];
    stop.attributes = UIMenuElementAttributesDestructive;
    UIMenu *tuning = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline
                                  children:@[lowLag, shortQueue]];
    UIMenu *end = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline
                               children:@[dump, stop]];
    NSArray<UIMenuElement *> *items = @[ keyboard, hud, frames, scale, tuning, end ];
    if (_steam) items = [@[ steam ] arrayByAddingObjectsFromArray:items];
    _menuButton.menu = [UIMenu menuWithTitle:@"" children:items];
}

+ (void)sceneWillResignActive {
    fprintf(stderr, "MetalDeck: not in front, guest paused\n");
    pinguin_gamepad_release();
    pinguin_native_set_paused(1);
}

+ (void)sceneDidBecomeActive {
    fprintf(stderr, "MetalDeck: in front, guest resumed\n");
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
