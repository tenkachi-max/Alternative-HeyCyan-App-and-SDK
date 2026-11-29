//
//  AppUI.m
//

#import "AppUI.h"

@implementation AppUI

+ (UIColor *)background    { return [UIColor blackColor]; }
+ (UIColor *)card          { return [UIColor colorWithRed:0.11 green:0.11 blue:0.12 alpha:1.0]; }
+ (UIColor *)cardBorder    { return [UIColor colorWithWhite:1.0 alpha:0.10]; }
+ (UIColor *)accent        { return [UIColor colorWithRed:0.10 green:0.76 blue:0.96 alpha:1.0]; }
+ (UIColor *)textPrimary   { return [UIColor whiteColor]; }
+ (UIColor *)textSecondary { return [UIColor colorWithWhite:1.0 alpha:0.60]; }

+ (UIView *)cardView {
    UIView *v = [[UIView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.backgroundColor = [self card];
    v.layer.cornerRadius = 22;
    v.layer.borderWidth = 1;
    v.layer.borderColor = [self cardBorder].CGColor;
    v.clipsToBounds = YES;
    return v;
}

+ (UIButton *)primaryButtonWithTitle:(NSString *)title {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    b.backgroundColor = [self accent];
    b.layer.cornerRadius = 26;
    [b.heightAnchor constraintEqualToConstant:52].active = YES;
    return b;
}

+ (UIButton *)secondaryButtonWithTitle:(NSString *)title {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[self textPrimary] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    b.backgroundColor = [self card];
    b.layer.cornerRadius = 22;
    b.layer.borderWidth = 1;
    b.layer.borderColor = [self cardBorder].CGColor;
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    return b;
}

+ (UILabel *)sectionLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    l.text = text;
    l.textColor = [self textPrimary];
    l.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    return l;
}

+ (UIControl *)tileWithSymbol:(NSString *)symbol title:(NSString *)title {
    UIControl *tile = [[UIControl alloc] init];
    tile.translatesAutoresizingMaskIntoConstraints = NO;
    tile.backgroundColor = [self card];
    tile.layer.cornerRadius = 20;
    tile.layer.borderWidth = 1;
    tile.layer.borderColor = [self cardBorder].CGColor;

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.tintColor = [self textPrimary];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.userInteractionEnabled = NO;

    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = title;
    label.textColor = [self textPrimary];
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 2;
    label.userInteractionEnabled = NO;

    [tile addSubview:icon];
    [tile addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:tile.centerXAnchor],
        [icon.topAnchor constraintEqualToAnchor:tile.topAnchor constant:22],
        [icon.widthAnchor constraintEqualToConstant:26],
        [icon.heightAnchor constraintEqualToConstant:26],
        [label.topAnchor constraintEqualToAnchor:icon.bottomAnchor constant:14],
        [label.leadingAnchor constraintEqualToAnchor:tile.leadingAnchor constant:8],
        [label.trailingAnchor constraintEqualToAnchor:tile.trailingAnchor constant:-8],
        [tile.heightAnchor constraintEqualToConstant:104],
    ]];
    return tile;
}

+ (void)applyGlobalAppearance {
    UINavigationBarAppearance *nav = [[UINavigationBarAppearance alloc] init];
    [nav configureWithOpaqueBackground];
    nav.backgroundColor = [self background];
    nav.shadowColor = [UIColor clearColor];
    nav.titleTextAttributes = @{ NSForegroundColorAttributeName: [self textPrimary] };
    nav.largeTitleTextAttributes = @{ NSForegroundColorAttributeName: [self textPrimary] };
    [UINavigationBar appearance].standardAppearance = nav;
    [UINavigationBar appearance].scrollEdgeAppearance = nav;
    [UINavigationBar appearance].compactAppearance = nav;
    [UINavigationBar appearance].tintColor = [self accent];

    UITabBarAppearance *tab = [[UITabBarAppearance alloc] init];
    [tab configureWithOpaqueBackground];
    tab.backgroundColor = [self card];
    [UITabBar appearance].standardAppearance = tab;
    [UITabBar appearance].scrollEdgeAppearance = tab;
    [UITabBar appearance].tintColor = [self textPrimary];
    [UITabBar appearance].unselectedItemTintColor = [self textSecondary];
}

@end
