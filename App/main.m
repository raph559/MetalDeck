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

// The engine reads its diagnostic switches with getenv before its first program runs. An "engine-env" file in its
// support folder (KEY=VALUE lines, PINGUIN_NATIVE_ keys only), put there from a computer, sets them for the next launch.
static void applyEngineEnvironment(void) {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    NSURL *file = [[support URLByAppendingPathComponent:@"Pinguin" isDirectory:YES]
        URLByAppendingPathComponent:@"engine-env"];
    NSString *text = [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSRange equals = [line rangeOfString:@"="];
        if (![line hasPrefix:@"PINGUIN_NATIVE_"] || equals.location == NSNotFound) continue;
        NSString *key = [line substringToIndex:equals.location];
        NSString *value = [[line substringFromIndex:equals.location + 1]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        setenv(key.UTF8String, value.UTF8String, 1);
    }
}

int main(int argc, char *argv[]) {
    mainStarted = CFAbsoluteTimeGetCurrent();
    @autoreleasepool {
        if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"MDTraceLaunch"] boolValue])
            setenv("PINGUIN_NATIVE_IPC_TRACE", "1", 1);
        applyEngineEnvironment();
        [PinguinEngine setPreparesCodeMemoryLater:YES];
        [MetalSessionController redirectHostErrors];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class));
    }
}
