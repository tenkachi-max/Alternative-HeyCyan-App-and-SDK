//
//  GlassesHub.m
//

#import "GlassesHub.h"
#import "ClaudeBridge.h"
#import <QCSDK/QCSDKManager.h>
#import <QCSDK/QCSDKCmdCreator.h>

NSString * const GlassesHubDidChangeNotification = @"GlassesHubDidChangeNotification";

@interface GlassesHub () <QCCentralManagerDelegate, QCSDKManagerDelegate>
@property (nonatomic, assign, readwrite) QCState state;
@property (nonatomic, assign, readwrite) NSInteger battery;
@property (nonatomic, assign, readwrite) BOOL charging;
@property (nonatomic, copy, readwrite, nullable) NSString *deviceName;
@end

@implementation GlassesHub

+ (instancetype)shared {
    static GlassesHub *hub;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ hub = [[GlassesHub alloc] init]; });
    return hub;
}

- (instancetype)init {
    if ((self = [super init])) {
        _battery = -1;
        _state = [QCCentralManager shared].deviceState;
        _deviceName = [QCCentralManager shared].connectedPeripheral.name;
    }
    return self;
}

- (void)claimDelegates {
    [QCCentralManager shared].delegate = self;
    [QCSDKManager shareInstance].delegate = self;
    [self didState:[QCCentralManager shared].deviceState];
}

- (void)notify {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:GlassesHubDidChangeNotification object:self];
    });
}

#pragma mark - Comandos

- (void)refreshBattery {
    if (self.state != QCStateConnected) return;
    [QCSDKCmdCreator getDeviceBattery:^(NSInteger battery, BOOL charging) {
        self.battery = battery;
        self.charging = charging;
        [self notify];
    } fail:^{}];
}

- (void)takeAIPhoto {
    if (self.state != QCStateConnected) return;
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeAIPhoto success:^{} fail:^(NSInteger mode) {
        NSLog(@"[GlassesHub] AI photo fail, mode %ld", (long)mode);
    }];
}

- (void)unbind {
    [[QCCentralManager shared] remove];
    self.battery = -1;
    [self notify];
}

#pragma mark - QCCentralManagerDelegate

- (void)didState:(QCState)state {
    BOOL becameConnected = (state == QCStateConnected && self.state != QCStateConnected);
    self.state = state;
    self.deviceName = [QCCentralManager shared].connectedPeripheral.name;
    if (state != QCStateConnected) self.battery = -1;
    [self notify];
    if (becameConnected || (state == QCStateConnected && self.battery < 0)) {
        // Pequeña espera para que el SDK termine de preparar la conexión.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [QCSDKCmdCreator setupDeviceDateTime:^(BOOL ok, NSError *err) {}];
            [self refreshBattery];
        });
    }
}

#pragma mark - QCSDKManagerDelegate

- (void)didUpdateBatteryLevel:(NSInteger)battery charging:(BOOL)charging {
    self.battery = battery;
    self.charging = charging;
    [self notify];
}

- (void)didReceiveAIChatImageData:(NSData *)imageData {
    NSLog(@"[GlassesHub] foto de IA recibida (%lu bytes)", (unsigned long)imageData.length);
    [[ClaudeBridge shared] handleGlassesImage:imageData];
    [self notify];
}

@end
