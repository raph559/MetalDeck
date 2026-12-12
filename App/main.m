#import <UIKit/UIKit.h>
#include <stdlib.h>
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

static double mainStarted;
double MDMainStartedTime(void) { return mainStarted; }

int main(int argc, char *argv[]) {
    mainStarted = CFAbsoluteTimeGetCurrent();
    @autoreleasepool {
        if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"MDTraceLaunch"] boolValue])
            setenv("PINGUIN_NATIVE_IPC_TRACE", "1", 1);
        [PinguinEngine setPreparesCodeMemoryLater:YES];
        [MetalSessionController redirectHostErrors];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class));
    }
}
