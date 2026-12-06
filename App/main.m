#import <UIKit/UIKit.h>
#import "MetalSessionController.h"
#import "MetalDeck-Swift.h"

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation SceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [MDHome makeController];
    [self.window makeKeyAndVisible];
}
- (void)sceneWillResignActive:(UIScene *)scene { [MetalSessionController sceneWillResignActive]; }
- (void)sceneDidBecomeActive:(UIScene *)scene { [MetalSessionController sceneDidBecomeActive]; }
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation AppDelegate
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        // Test: a 512 MiB translation cache, read when the engine reserves its code memory as the app opens.
        setenv("PINGUIN_NATIVE_JIT_KB", "524288", 1);
        [MetalSessionController redirectHostErrors];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class));
    }
}
