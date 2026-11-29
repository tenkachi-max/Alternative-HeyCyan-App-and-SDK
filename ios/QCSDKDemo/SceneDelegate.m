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
#import "QCSDKDemo-Swift.h"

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

    // Interfaz nueva en SwiftUI (LentesUI.swift).
    UIViewController *root = [LentesUI makeRootViewController];
    self.window.rootViewController = root;
    [self.window makeKeyAndVisible];
    [[GlassesHub shared] claimDelegates];
}

@end
