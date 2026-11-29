//
//  SceneDelegate.m
//  QCSDKDemo
//
//  Created by Codex on 2024/10/03.
//

#import "SceneDelegate.h"
#import "ViewController.h"
#import "scan/AppUI.h"
#import "scan/GlassesHub.h"
#import "scan/HomeViewController.h"
#import "scan/AssistantViewController.h"
#import "scan/SettingsViewController.h"

API_AVAILABLE(ios(13.0))
@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.backgroundColor = [UIColor blackColor];
    self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [AppUI applyGlobalAppearance];

    UINavigationController *home = [[UINavigationController alloc] initWithRootViewController:[HomeViewController new]];
    home.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Inicio" image:[UIImage systemImageNamed:@"house"] selectedImage:[UIImage systemImageNamed:@"house.fill"]];

    UINavigationController *ai = [[UINavigationController alloc] initWithRootViewController:[AssistantViewController new]];
    ai.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"IA" image:[UIImage systemImageNamed:@"sparkles"] selectedImage:[UIImage systemImageNamed:@"sparkles"]];

    UINavigationController *settings = [[UINavigationController alloc] initWithRootViewController:[SettingsViewController new]];
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Configuración" image:[UIImage systemImageNamed:@"gearshape"] selectedImage:[UIImage systemImageNamed:@"gearshape.fill"]];

    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.viewControllers = @[home, ai, settings];

    self.window.rootViewController = tabs;
    [self.window makeKeyAndVisible];
    [[GlassesHub shared] claimDelegates];
}

@end
