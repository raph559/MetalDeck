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

static _Atomic unsigned frames_received;
// The X frame count at which a waiting game counts as shown (0: none waits). A game that draws with Vulkan or OpenGL
// sends no X frames while it loads; one drawing through X sends them at its frame rate.
static _Atomic unsigned x_frames_wanted;
static const unsigned XFramesShown = 10;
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

// The menu button's look as drawn over a game, at the button's resting opacity (0.85): its glass, its rim, its glyphs.
static UIColor *CapsuleGlass(void) {
    return [UIColor colorWithRed:0x0b / 255.0 green:0x0f / 255.0 blue:0x18 / 255.0 alpha:0.62 * 0.85];
}

static UIColor *CapsuleRim(void) {
    return [UIColor colorWithRed:0xb4 / 255.0 green:0xd6 / 255.0 blue:1 alpha:0.2 * 0.85];
}

static UIColor *CapsuleGlyph(void) {
    return [UIColor colorWithRed:0xd9 / 255.0 green:0xe0 / 255.0 blue:0xe9 / 255.0 alpha:1];
}

// Over a game a tap on ⋯ widens its disc in place into a capsule: the keyboard on the left, the menu where ⋯ was. The
// capsule is a left half disc, a middle and a right half disc, so offsets and a scale alone take it from the disc to
// the capsule with its rim whole; with Reduce Motion it fades from one to the other. 88 by 44 points, the menu
// button's 44 on its right: the shape is 80 by 36 inside, as the button's disc is 36 inside its 44.
@interface MenuCapsule : UIView
@property(nonatomic, copy) void (^keyboard)(void);
@property(nonatomic, copy) void (^menu)(void);
- (void)setKeyboardShown:(BOOL)shown;
// The open or closed look, in an animation block or not; `calm` is Reduce Motion's.
- (void)showOpen:(BOOL)open calm:(BOOL)calm;
- (void)stopAnimations;
// VoiceOver goes to the keyboard.
- (void)announce;
@end

@implementation MenuCapsule {
    UIView *_left;      // the left half disc, slid from the disc's left half to the capsule's left end
    UIView *_farLeft;   // the same at the capsule's left end, for Reduce Motion's fade
    UIView *_middle;    // grown from nothing at the disc's middle
    UIView *_right;
    UIView *_divider;
    UIView *_keyboardSlot;
    UIButton *_keyboardButton;
}

static UIView *CapsuleHalf(CGRect frame, BOOL left) {
    UIView *half = [[UIView alloc] initWithFrame:frame];
    half.userInteractionEnabled = NO;
    CGPoint center = CGPointMake(left ? 18 : 0, 18);
    CGFloat from = -M_PI_2, to = M_PI_2;
    UIBezierPath *fill = [UIBezierPath bezierPathWithArcCenter:center radius:18 startAngle:from endAngle:to clockwise:!left];
    [fill closePath];
    CAShapeLayer *glass = [CAShapeLayer layer];
    glass.path = fill.CGPath;
    glass.fillColor = CapsuleGlass().CGColor;
    [half.layer addSublayer:glass];
    // The rim inside the shape, as the button's.
    CAShapeLayer *rim = [CAShapeLayer layer];
    rim.path = [UIBezierPath bezierPathWithArcCenter:center radius:17.5 startAngle:from endAngle:to clockwise:!left].CGPath;
    rim.fillColor = nil;
    rim.strokeColor = CapsuleRim().CGColor;
    rim.lineWidth = 1;
    [half.layer addSublayer:rim];
    return half;
}

static UIButton *CapsuleButton(NSString *symbol, NSString *label) {
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.image = [UIImage systemImageNamed:symbol
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15
                                                                                             weight:UIImageSymbolWeightSemibold]];
    config.baseForegroundColor = CapsuleGlyph();
    config.contentInsets = NSDirectionalEdgeInsetsZero;
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    button.accessibilityLabel = label;
    button.alpha = 0.85;
    // Pressed it sinks and dims, as the menu button does; with Reduce Motion it only dims.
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

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _left = CapsuleHalf(CGRectMake(4, 4, 18, 36), YES);
    _farLeft = CapsuleHalf(CGRectMake(4, 4, 18, 36), YES);
    _right = CapsuleHalf(CGRectMake(66, 4, 18, 36), NO);
    _middle = [[UIView alloc] initWithFrame:CGRectMake(22, 4, 44, 36)];
    _middle.userInteractionEnabled = NO;
    _middle.backgroundColor = CapsuleGlass();
    for (NSNumber *y in @[@0, @35]) {
        CALayer *edge = [CALayer layer];
        edge.frame = CGRectMake(0, y.doubleValue, 44, 1);
        edge.backgroundColor = CapsuleRim().CGColor;
        [_middle.layer addSublayer:edge];
    }
    _divider = [[UIView alloc] initWithFrame:CGRectMake(43.5, 13, 1, 18)];
    _divider.userInteractionEnabled = NO;
    _divider.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12 * 0.85];
    _keyboardSlot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    _keyboardButton = CapsuleButton(@"keyboard", @"Keyboard");
    _keyboardButton.frame = _keyboardSlot.bounds;
    [_keyboardButton addTarget:self action:@selector(keyboardTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
    [_keyboardSlot addSubview:_keyboardButton];
    UIButton *menu = CapsuleButton(@"ellipsis", @"Menu");
    menu.frame = CGRectMake(44, 0, 44, 44);
    [menu addTarget:self action:@selector(menuTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
    for (UIView *view in @[_farLeft, _left, _middle, _right, _divider, _keyboardSlot, menu]) [self addSubview:view];
    [self showOpen:NO calm:NO];
    return self;
}

- (void)keyboardTapped {
    if (self.keyboard) self.keyboard();
}

- (void)menuTapped {
    if (self.menu) self.menu();
}

- (void)setKeyboardShown:(BOOL)shown {
    UIButtonConfiguration *config = _keyboardButton.configuration;
    config.image = [UIImage systemImageNamed:shown ? @"keyboard.chevron.compact.down" : @"keyboard"
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15
                                                                                             weight:UIImageSymbolWeightSemibold]];
    _keyboardButton.configuration = config;
}

- (void)showOpen:(BOOL)open calm:(BOOL)calm {
    // Closed, the left half covers the disc's left half and the middle is nothing at the disc's middle, its right edge
    // where the right half starts.
    CGAffineTransform disc = CGAffineTransformMakeTranslation(44, 0);
    CGFloat none = 0.001;
    CGAffineTransform shut = CGAffineTransformScale(CGAffineTransformMakeTranslation(22 * (1 - none), 0), none, 1);
    if (calm) {
        _left.transform = disc;
        _left.alpha = open ? 0 : 1;
        _farLeft.alpha = open ? 1 : 0;
        _middle.transform = CGAffineTransformIdentity;
        _middle.alpha = open ? 1 : 0;
        _keyboardSlot.transform = CGAffineTransformIdentity;
    } else {
        _left.transform = open ? CGAffineTransformIdentity : disc;
        _left.alpha = 1;
        _farLeft.alpha = 0;
        _middle.transform = open ? CGAffineTransformIdentity : shut;
        _middle.alpha = 1;
        _keyboardSlot.transform = open ? CGAffineTransformIdentity
                                       : CGAffineTransformScale(CGAffineTransformMakeTranslation(44, 0), 0.5, 0.5);
    }
    _keyboardSlot.alpha = open ? 1 : 0;
    _divider.alpha = open ? 1 : 0;
}

- (void)stopAnimations {
    for (UIView *view in self.subviews) [view.layer removeAllAnimations];
}

- (void)announce {
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, _keyboardButton);
}
@end

@implementation MetalSessionController {
    Screen *_screen;
    PerformanceHUD *_hud;
    UIButton *_menuButton;
    // Over a game, the capsule ⋯ widens into, and what takes a touch anywhere else while it is open.
    MenuCapsule *_capsule;
    UIControl *_catcher;
    BOOL _capsuleOpen;
    UIView *_status;
    UILabel *_statusLabel;
    UILabel *_loading;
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
    [self openMenuCapsule];
}

// The capsule takes the button's place, drawn as its disc at first, then widens; the button comes back once the
// capsule has closed to its disc again.
- (void)openMenuCapsule {
    if (_capsuleOpen) return;
    _capsuleOpen = YES;
    BOOL calm = UIAccessibilityIsReduceMotionEnabled();
    MenuCapsule *capsule = _capsule;
    [capsule setKeyboardShown:_screen.isFirstResponder];
    // Opened again while it closes, it widens from where it is.
    if (capsule.hidden) {
        [capsule stopAnimations];
        [UIView performWithoutAnimation:^{ [capsule showOpen:NO calm:calm]; }];
    }
    capsule.hidden = NO;
    _menuButton.hidden = YES;
    _catcher.hidden = NO;
    [UIView animateWithDuration:calm ? 0.2 : 0.34 delay:0 usingSpringWithDamping:calm ? 1 : 0.84
          initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ [capsule showOpen:YES calm:calm]; }
                     completion:nil];
    [capsule announce];
    [self emit:@"MetalDeck: menu button: keyboard and menu shown"];
}

- (void)closeMenuCapsuleAnimated:(BOOL)animated {
    if (!_capsuleOpen) return;
    _capsuleOpen = NO;
    _catcher.hidden = YES;
    BOOL calm = UIAccessibilityIsReduceMotionEnabled();
    MenuCapsule *capsule = _capsule;
    __weak MetalSessionController *weak = self;
    void (^closed)(BOOL) = ^(BOOL finished) {
        MetalSessionController *strong = weak;
        if (!strong || strong->_capsuleOpen) return;
        capsule.hidden = YES;
        strong->_menuButton.hidden = NO;
    };
    if (!animated) {
        [capsule stopAnimations];
        [UIView performWithoutAnimation:^{ [capsule showOpen:NO calm:calm]; }];
        closed(YES);
        return;
    }
    [UIView animateWithDuration:calm ? 0.18 : 0.22 delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn
                     animations:^{ [capsule showOpen:NO calm:calm]; }
                     completion:closed];
}

- (void)catcherTouched {
    [self closeMenuCapsuleAnimated:YES];
    [self emit:@"MetalDeck: menu button: closed by a touch elsewhere"];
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
    [self.view insertSubview:view belowSubview:_catcher];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    _hud = [[PerformanceHUD alloc] initWithSource:_screen];

    _menuButton = [MetalSessionController menuButton];
    [_menuButton addTarget:self action:@selector(openAppMenu) forControlEvents:UIControlEventPrimaryActionTriggered];
    // A touch anywhere but on the capsule closes it, and goes no further: not to the game, nor to its controls.
    _catcher = [UIControl new];
    _catcher.hidden = YES;
    _catcher.isAccessibilityElement = YES;
    _catcher.accessibilityLabel = @"Close";
    [_catcher addTarget:self action:@selector(catcherTouched) forControlEvents:UIControlEventTouchDown];
    _capsule = [MenuCapsule new];
    _capsule.hidden = YES;
    __weak MetalSessionController *weakSelf = self;
    _capsule.keyboard = ^{
        MetalSessionController *strong = weakSelf;
        if (!strong) return;
        [strong toggleKeyboard];
        [strong closeMenuCapsuleAnimated:YES];
        [strong emit:strong->_screen.isFirstResponder ? @"MetalDeck: menu button: keyboard opened"
                                                      : @"MetalDeck: menu button: keyboard closed"];
    };
    _capsule.menu = ^{
        MetalSessionController *strong = weakSelf;
        if (!strong) return;
        [strong closeMenuCapsuleAnimated:YES];
        [strong emit:@"MetalDeck: menu button: menu opened"];
        void (^handler)(void) = strong.menuHandler;
        if (handler) handler();
    };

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

    _loading = [UILabel new];
    _loading.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    _loading.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    _loading.textAlignment = NSTextAlignmentCenter;
    _loading.numberOfLines = 2;
    _loading.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    _loading.layer.cornerRadius = 12;
    _loading.layer.masksToBounds = YES;
    _loading.hidden = YES;

    for (UIView *view in @[_screen, _hud, _loading, _status, _catcher, _menuButton, _capsule]) {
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
        [_catcher.topAnchor constraintEqualToAnchor:all.topAnchor],
        [_catcher.leadingAnchor constraintEqualToAnchor:all.leadingAnchor],
        [_catcher.trailingAnchor constraintEqualToAnchor:all.trailingAnchor],
        [_catcher.bottomAnchor constraintEqualToAnchor:all.bottomAnchor],
        [_capsule.topAnchor constraintEqualToAnchor:_menuButton.topAnchor],
        [_capsule.trailingAnchor constraintEqualToAnchor:_menuButton.trailingAnchor],
        [_capsule.widthAnchor constraintEqualToConstant:88],
        [_capsule.heightAnchor constraintEqualToConstant:44],
    ]];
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
        [_loading.centerXAnchor constraintEqualToAnchor:all.centerXAnchor],
        [_loading.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [_loading.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor multiplier:0.9],
        [_loading.heightAnchor constraintGreaterThanOrEqualToConstant:36],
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
    [self closeMenuCapsuleAnimated:NO];
    _gameOnScreen = NO;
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

- (uint64_t)gameFrames {
    return _screen.gpuFrames;
}

- (void)steamSessionEnded {
    [self closeMenuCapsuleAnimated:NO];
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

- (void)gameShown:(unsigned)request from:(const char *)from {
    if (request != _showRequest || !_shown) return;
    void (^ready)(void) = _shown;
    _shown = nil;
    atomic_store(&x_frames_wanted, 0);
    fprintf(stderr, "MetalDeck: the game's first image came from %s after %.1f s\n", from,
            CACurrentMediaTime() - _showAsked);
    ready();
}

- (void)setMode:(MetalScreenMode)mode {
    [self closeMenuCapsuleAnimated:NO];
    _mode = mode;
    [self updateMenu];
}

- (void)setScreenShown:(BOOL)shown {
    _screenShown = shown;
    if (shown) {
        [self watchForStall];
    } else {
        [self closeMenuCapsuleAnimated:NO];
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
    double share = self.renderScale / 100;
    CGFloat scale = (window.windowScene.screen.nativeScale ?: 1) * share;
    unsigned width = (unsigned)lround(longSide * scale), height = ((unsigned)lround(shortSide * scale)) & ~1u;
    // A width in eights: down at native, to stay on the display; below it the nearest one, which keeps the display's
    // shape when the image is stretched.
    width = (width + (share < 1 ? 4 : 0)) & ~7u;
    return [NSString stringWithFormat:@"%ux%u", width, height];
}

// Resizes the Steam session's running X screen to what full screen and renderScale ask for, when it has another size,
// under a running game too: every change of size comes through here. Resizes run one after another: each is several
// requests to the server.
- (void)fitXScreen {
    static dispatch_queue_t resizes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ resizes = dispatch_queue_create("MetalDeck.resize", DISPATCH_QUEUE_SERIAL); });
    UIWindow *window = _geometryWindow ?: self.view.window;
    if (!_steamSession || !_screen.rfb || !window) return;
    NSString *geometry = [self geometryForWindow:window];
    if ([geometry isEqualToString:_geometry]) return;
    _geometry = geometry;
    NSArray<NSString *> *size = [geometry componentsSeparatedByString:@"x"];
    int width = size[0].intValue, height = size[1].intValue;
    void (^log)(NSString *) = _screen.log;
    __weak MetalSessionController *weak = self;
    dispatch_async(resizes, ^{
        int status = pinguin_native_x11_resize(width, height);
        dispatch_async(dispatch_get_main_queue(), ^{
            MetalSessionController *strong = weak;
            if (strong && status && [strong->_geometry isEqualToString:geometry]) strong->_geometry = nil;
            if (log) log([NSString stringWithFormat:@"MetalDeck: X screen %@%@", geometry, status ? @" not set" : @""]);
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

- (BOOL)hudShown { return [NSUserDefaults.standardUserDefaults boolForKey:HUDEnabledKey]; }

- (void)setHudShown:(BOOL)shown {
    [NSUserDefaults.standardUserDefaults setBool:shown forKey:HUDEnabledKey];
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

- (double)renderScale {
    double percent = [NSUserDefaults.standardUserDefaults doubleForKey:@"renderScale"];
    return percent >= 25 && percent <= 100 ? percent : 100;
}

- (void)setRenderScale:(double)percent {
    if (percent < 25 || percent > 100) return;
    [NSUserDefaults.standardUserDefaults setDouble:percent forKey:@"renderScale"];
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
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    __weak MetalSessionController *weak = self;
    Screen *screen = _screen;
    UIAction *keyboard = [UIAction actionWithTitle:@"Keyboard" image:[UIImage systemImageNamed:@"keyboard"] identifier:nil
                                           handler:^(UIAction *action) { [weak toggleKeyboard]; }];

    UIAction *toggle = [UIAction actionWithTitle:@"Show HUD" image:nil identifier:nil handler:^(UIAction *action) {
        [weak setHudShown:![defaults boolForKey:HUDEnabledKey]];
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
