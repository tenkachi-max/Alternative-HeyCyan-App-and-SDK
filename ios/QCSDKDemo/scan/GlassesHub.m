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
@property (nonatomic, strong) NSMutableArray<NSString *> *log;
@property (nonatomic, strong) NSDate *lastVoiceTrigger;
@property (nonatomic, strong) NSDate *lastImageAt;
@property (nonatomic, strong) NSDate *lastPhotoReady;
@property (nonatomic, strong) NSDate *lastAutoPhotoRequest;
- (void)notify;
- (void)addLog:(NSString *)line;
- (NSString *)hex:(NSData *)data;
- (void)collectData:(id)obj into:(NSMutableArray<NSData *> *)out depth:(NSInteger)depth;
- (NSString *)handleReportType:(NSInteger)type report:(NSDictionary *)report;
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
        _log = [NSMutableArray array];
        // Escuchamos las notificaciones internas del SDK para detectar los botones de los lentes.
        for (NSString *n in @[@"QCDataUpdateReportNotification", @"OdmNotify_D2P"]) {
            [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sdkNotification:) name:n object:nil];
        }
    }
    return self;
}

#pragma mark - Señales de los lentes (botón de IA, foto lista)

- (NSArray<NSString *> *)eventLog { return [self.log copy]; }

- (void)clearEventLog {
    [self.log removeAllObjects];
    [self notify];
}

- (void)addLog:(NSString *)line {
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"HH:mm:ss";
    NSString *entry = [NSString stringWithFormat:@"%@  %@", [f stringFromDate:[NSDate date]], line];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.log insertObject:entry atIndex:0];
        while (self.log.count > 80) [self.log removeLastObject];
        [self notify];
    });
}

- (NSString *)hex:(NSData *)data {
    const uint8_t *b = data.bytes;
    NSUInteger n = MIN((NSUInteger)40, data.length);
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i++) [s appendFormat:@"%02x ", b[i]];
    if (data.length > n) [s appendFormat:@"… (%lu bytes)", (unsigned long)data.length];
    return s;
}

- (void)collectData:(id)obj into:(NSMutableArray<NSData *> *)out depth:(NSInteger)depth {
    if (!obj || depth > 3) return;
    if ([obj isKindOfClass:[NSData class]]) { [out addObject:obj]; return; }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        for (id v in [(NSDictionary *)obj allValues]) [self collectData:v into:out depth:depth + 1];
    } else if ([obj isKindOfClass:[NSArray class]]) {
        for (id v in (NSArray *)obj) [self collectData:v into:out depth:depth + 1];
    }
}

- (void)sdkNotification:(NSNotification *)note {
    NSString *name = note.name;
    if (!([name hasPrefix:@"Odm"] || [name hasPrefix:@"QC"] || [name containsString:@"D2P"])) return;

    // El SDK publica los reportes de los lentes como un diccionario con "type"
    // (1 fotos/videos, 2 foto de IA lista, 3 botón de IA/micrófono, 5 batería, 0x71/0x72 imagen).
    NSDictionary *report = [note.object isKindOfClass:[NSDictionary class]] ? (NSDictionary *)note.object : nil;
    id typeValue = report[@"type"];
    if (report && [typeValue respondsToSelector:@selector(integerValue)]) {
        NSInteger type = [typeValue integerValue];
        if (type == 0x71 || type == 0x72) return; // trozos de imagen: demasiado ruido
        NSMutableArray *parts = [NSMutableArray array];
        for (id key in report) {
            if ([key isEqual:@"data"]) continue;
            [parts addObject:[NSString stringWithFormat:@"%@=%@", key, report[key]]];
        }
        NSString *desc = [parts componentsJoinedByString:@", "];
        NSString *event = [self handleReportType:type report:report];
        [self addLog:[NSString stringWithFormat:@"Reporte tipo %ld%@ %@", (long)type,
                      event.length ? [NSString stringWithFormat:@" [%@]", event] : @"", desc]];
        return;
    }

    NSMutableArray<NSData *> *datas = [NSMutableArray array];
    [self collectData:note.object into:datas depth:0];
    [self collectData:note.userInfo into:datas depth:0];

    if (datas.count == 0) {
        NSString *info = note.userInfo ? [note.userInfo.description stringByReplacingOccurrencesOfString:@"\n" withString:@" "] : @"";
        if (info.length > 160) info = [[info substringToIndex:160] stringByAppendingString:@"…"];
        [self addLog:[NSString stringWithFormat:@"%@ %@", name, info]];
        return;
    }
    for (NSData *d in datas) {
        // Solo paquetes cortos: los largos son trozos de fotos y llenarían el registro.
        if (d.length > 40) continue;
        [self addLog:[NSString stringWithFormat:@"%@ | %@", name, [self hex:d]]];
    }
}

- (NSString *)handleReportType:(NSInteger)type report:(NSDictionary *)report {
    if (type == 3) {
        // Algunos lentes mandan también el "soltar" (valor 0): solo reaccionamos a la activación.
        id value = report[@"value"] ?: report[@"state"] ?: report[@"status"];
        if (value && [value respondsToSelector:@selector(integerValue)] && [value integerValue] == 0) return @"botón de IA (fin)";
        if (self.lastVoiceTrigger && [[NSDate date] timeIntervalSinceDate:self.lastVoiceTrigger] < 2.5) return @"botón de IA (repetido)";
        self.lastVoiceTrigger = [NSDate date];
        dispatch_async(dispatch_get_main_queue(), ^{ [[ClaudeBridge shared] askWithoutImage]; });
        return @"BOTÓN DE VOZ";
    }
    if (type == 2) {
        self.lastPhotoReady = [NSDate date];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BOOL arrived = self.lastImageAt && [self.lastImageAt timeIntervalSinceDate:self.lastPhotoReady] > -0.5;
            BOOL recentlyRequested = self.lastAutoPhotoRequest && [[NSDate date] timeIntervalSinceDate:self.lastAutoPhotoRequest] < 10;
            if (!arrived && !recentlyRequested) {
                self.lastAutoPhotoRequest = [NSDate date];
                [self addLog:@"Foto lista sin imagen: pidiendo foto de IA"];
                [self takeAIPhoto];
            }
        });
        return @"FOTO LISTA";
    }
    return @"";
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

- (void)didUpdateMediaWithPhotoCount:(NSInteger)photo videoCount:(NSInteger)video audioCount:(NSInteger)audio type:(NSInteger)type {
    [self addLog:[NSString stringWithFormat:@"Media: tipo %ld (fotos %ld, videos %ld, audios %ld)", (long)type, (long)photo, (long)video, (long)audio]];
}

- (void)didUpdateBatteryLevel:(NSInteger)battery charging:(BOOL)charging {
    self.battery = battery;
    self.charging = charging;
    [self notify];
}

- (void)didReceiveAIChatImageData:(NSData *)imageData {
    NSLog(@"[GlassesHub] foto de IA recibida (%lu bytes)", (unsigned long)imageData.length);
    self.lastImageAt = [NSDate date];
    [self addLog:[NSString stringWithFormat:@"Foto de IA recibida (%lu bytes)", (unsigned long)imageData.length]];
    [[ClaudeBridge shared] handleGlassesImage:imageData];
    [self notify];
}

@end
