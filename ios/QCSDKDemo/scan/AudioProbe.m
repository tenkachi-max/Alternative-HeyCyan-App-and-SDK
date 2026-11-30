//
//  AudioProbe.m
//

#import "AudioProbe.h"
#import "GlassesHub.h"
#import "ClaudeBridge.h"
#import "QCCentralManager.h"
#import <QCSDK/QCSDKCmdCreator.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <ExternalAccessory/ExternalAccessory.h>

static const NSInteger kPhaseButton = 1;   // la persona aprieta el botón de voz y habla
static const NSInteger kPhaseSpeech = 2;   // modo "reconocimiento de voz" del SDK y habla

#pragma mark - Intermediario del delegado Bluetooth

/// Se pone delante del delegado del SDK: ve todo lo que llega por Bluetooth LE y se lo
/// pasa igual al SDK, salvo las respuestas a lo que pidió la propia prueba.
@interface AudioProbeDelegateProxy : NSProxy <CBPeripheralDelegate>
@property (nonatomic, strong, nullable) id target;
@property (nonatomic, assign) BOOL swallowDiscovery;
@property (nonatomic, assign) NSInteger pendingCharacteristicDiscoveries;
@property (nonatomic, strong) NSMutableSet<CBUUID *> *probeNotifyCharacteristics;
@property (nonatomic, copy, nullable) void (^onValue)(CBCharacteristic *characteristic, NSData *value);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *line);
- (instancetype)initWithTarget:(nullable id)target;
@end

@implementation AudioProbeDelegateProxy

- (instancetype)initWithTarget:(id)target {
    _target = target;
    _probeNotifyCharacteristics = [NSMutableSet set];
    return self;
}

- (BOOL)respondsToSelector:(SEL)sel {
    if (sel == @selector(peripheral:didUpdateValueForCharacteristic:error:) ||
        sel == @selector(peripheral:didDiscoverServices:) ||
        sel == @selector(peripheral:didDiscoverCharacteristicsForService:error:) ||
        sel == @selector(peripheral:didUpdateNotificationStateForCharacteristic:error:)) return YES;
    return [self.target respondsToSelector:sel];
}

- (BOOL)conformsToProtocol:(Protocol *)protocol {
    return protocol == @protocol(CBPeripheralDelegate) || [self.target conformsToProtocol:protocol];
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    NSMethodSignature *sig = [self.target methodSignatureForSelector:sel];
    return sig ?: [NSObject instanceMethodSignatureForSelector:@selector(description)];
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    if ([self.target respondsToSelector:invocation.selector]) [invocation invokeWithTarget:self.target];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (!error && characteristic.value && self.onValue) self.onValue(characteristic, characteristic.value);
    // Los canales que activó la prueba no se le pasan al SDK: no los espera.
    if ([self.probeNotifyCharacteristics containsObject:characteristic.UUID]) return;
    if ([self.target respondsToSelector:_cmd]) [self.target peripheral:peripheral didUpdateValueForCharacteristic:characteristic error:error];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (!self.swallowDiscovery) {
        if ([self.target respondsToSelector:_cmd]) [self.target peripheral:peripheral didDiscoverServices:error];
        return;
    }
    if (error && self.onLog) self.onLog([NSString stringWithFormat:@"Error buscando servicios: %@", error.localizedDescription]);
    for (CBService *service in peripheral.services) {
        if (service.characteristics) continue;
        self.pendingCharacteristicDiscoveries++;
        [peripheral discoverCharacteristics:nil forService:service];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (!self.swallowDiscovery) {
        if ([self.target respondsToSelector:_cmd]) [self.target peripheral:peripheral didDiscoverCharacteristicsForService:service error:error];
        return;
    }
    self.pendingCharacteristicDiscoveries--;
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if ([self.probeNotifyCharacteristics containsObject:characteristic.UUID]) {
        if (error && self.onLog) {
            self.onLog([NSString stringWithFormat:@"No se pudo activar el canal %@: %@", characteristic.UUID.UUIDString, error.localizedDescription]);
        }
        return;
    }
    if ([self.target respondsToSelector:_cmd]) [self.target peripheral:peripheral didUpdateNotificationStateForCharacteristic:characteristic error:error];
}

@end

#pragma mark - Prueba

@interface AudioProbe ()
@property (nonatomic, assign, readwrite) BOOL running;
@property (nonatomic, copy, nullable) void (^progress)(NSString *, NSInteger);
@property (nonatomic, copy, nullable) void (^completion)(NSString *);
@property (nonatomic, strong) NSMutableString *report;
@property (nonatomic, strong, nullable) CBPeripheral *peripheral;
@property (nonatomic, strong, nullable) AudioProbeDelegateProxy *proxy;
@property (nonatomic, strong) NSMutableArray<CBCharacteristic *> *enabledByProbe;
@property (nonatomic, assign) NSInteger phase;   // 0 = no se cuenta
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableDictionary<NSString *, NSMutableDictionary *> *> *stats;
@property (nonatomic, strong, nullable) NSTimer *ticker;
@property (nonatomic, assign) NSUInteger token;
@property (nonatomic, assign) BOOL wasSuspended;
@property (nonatomic, assign) BOOL observing;
- (void)finish;
@end

@implementation AudioProbe

+ (instancetype)shared {
    static AudioProbe *probe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ probe = [[AudioProbe alloc] init]; });
    return probe;
}

- (instancetype)init {
    if ((self = [super init])) {
        _report = [NSMutableString string];
        _enabledByProbe = [NSMutableArray array];
        _stats = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)line:(NSString *)text {
    [self.report appendString:text];
    [self.report appendString:@"\n"];
}

- (NSString *)hex:(NSData *)data max:(NSUInteger)max {
    const uint8_t *b = data.bytes;
    NSUInteger n = MIN(max, data.length);
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i++) [s appendFormat:@"%02x ", b[i]];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

- (NSString *)propertiesText:(CBCharacteristicProperties)p {
    NSMutableArray *parts = [NSMutableArray array];
    if (p & CBCharacteristicPropertyRead) [parts addObject:@"leer"];
    if (p & CBCharacteristicPropertyWrite) [parts addObject:@"escribir"];
    if (p & CBCharacteristicPropertyWriteWithoutResponse) [parts addObject:@"escribir-rápido"];
    if (p & CBCharacteristicPropertyNotify) [parts addObject:@"avisar"];
    if (p & CBCharacteristicPropertyIndicate) [parts addObject:@"indicar"];
    return [parts componentsJoinedByString:@","];
}

#pragma mark Inicio

- (void)startWithProgress:(void (^)(NSString *, NSInteger))progress completion:(void (^)(NSString *))completion {
    if (self.running) return;
    CBPeripheral *peripheral = [QCCentralManager shared].connectedPeripheral;
    if ([GlassesHub shared].state != QCStateConnected || !peripheral) {
        completion(@"Los lentes no están conectados. Conéctalos y vuelve a intentarlo.");
        return;
    }
    self.running = YES;
    NSUInteger t = ++self.token;
    self.progress = progress;
    self.completion = completion;
    self.peripheral = peripheral;
    [self.report setString:@""];
    [self.stats removeAllObjects];
    [self.enabledByProbe removeAllObjects];
    self.phase = 0;

    // Mientras dura la prueba, el botón de los lentes no activa al asistente (ni el modo llamada).
    self.wasSuspended = [ClaudeBridge shared].suspended;
    [ClaudeBridge shared].suspended = YES;
    [[ClaudeBridge shared] stop];

    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    [self line:[NSString stringWithFormat:@"PRUEBA DE AUDIO POR DATOS — %@ — %@", peripheral.name ?: @"lentes", [f stringFromDate:[NSDate date]]]];
    [self reportAccessories:@"iAP2 al empezar"];

    // Escuchar por debajo del SDK.
    AudioProbeDelegateProxy *proxy = [[AudioProbeDelegateProxy alloc] initWithTarget:peripheral.delegate];
    __weak typeof(self) weakSelf = self;
    proxy.onValue = ^(CBCharacteristic *c, NSData *value) {
        [weakSelf count:[@"BLE " stringByAppendingString:c.UUID.UUIDString] data:value];
    };
    proxy.onLog = ^(NSString *text) { [weakSelf line:text]; };
    self.proxy = proxy;
    peripheral.delegate = proxy;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(anyNotification:) name:nil object:nil];
    self.observing = YES;

    // Buscar servicios y canales que el SDK no haya revisado.
    proxy.swallowDiscovery = YES;
    [peripheral discoverServices:nil];
    [self countdown:@"Preparando la prueba… no hagas nada todavía." seconds:4 token:t then:^{
        [weakSelf afterDiscovery:t];
    }];
}

- (void)afterDiscovery:(NSUInteger)t {
    if (t != self.token) return;
    self.proxy.swallowDiscovery = NO;
    CBPeripheral *peripheral = self.peripheral;
    [self line:[NSString stringWithFormat:@"\nBLUETOOTH LE: %lu servicios", (unsigned long)peripheral.services.count]];
    for (CBService *service in peripheral.services) {
        [self line:[NSString stringWithFormat:@"Servicio %@", service.UUID.UUIDString]];
        for (CBCharacteristic *c in service.characteristics) {
            BOOL canNotify = (c.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate)) != 0;
            NSString *state = @"";
            if (canNotify && c.isNotifying) state = @" (el SDK ya lo escucha)";
            else if (canNotify) {
                state = @" (lo activa la prueba)";
                [self.proxy.probeNotifyCharacteristics addObject:c.UUID];
                [self.enabledByProbe addObject:c];
                [peripheral setNotifyValue:YES forCharacteristic:c];
            }
            [self line:[NSString stringWithFormat:@"  · %@ [%@]%@", c.UUID.UUIDString, [self propertiesText:c.properties], state]];
        }
    }

    [QCSDKCmdCreator getVoiceWakeupWithFinished:^(BOOL ok, NSError *error, id result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self line:[NSString stringWithFormat:@"Activación por voz: %@ (resultado %@)", ok ? @"respondió" : @"falló", result ?: error.localizedDescription ?: @"-"]];
        });
    }];

    __weak typeof(self) weakSelf = self;
    self.phase = kPhaseButton;
    [self countdown:@"Aprieta UNA vez el botón de voz de los lentes y cuenta en voz alta del 1 al 20." seconds:12 token:t then:^{
        [weakSelf startSpeechPhase:t];
    }];
}

- (void)startSpeechPhase:(NSUInteger)t {
    if (t != self.token) return;
    self.phase = 0;
    __weak typeof(self) weakSelf = self;
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognition success:^{
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf line:@"\nModo reconocimiento de voz: los lentes lo aceptaron"]; });
    } fail:^(NSInteger mode) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf line:[NSString stringWithFormat:@"\nModo reconocimiento de voz: los lentes lo rechazaron (modo actual %ld)", (long)mode]];
        });
    }];
    self.phase = kPhaseSpeech;
    [self countdown:@"Ahora, SIN apretar nada, vuelve a contar en voz alta del 1 al 20." seconds:10 token:t then:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.token) return;
        self.phase = 0;
        [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognitionStop success:^{} fail:^(NSInteger mode) {}];
        [self finish];
    }];
}

#pragma mark Conteo

- (void)countdown:(NSString *)step seconds:(NSInteger)seconds token:(NSUInteger)t then:(void (^)(void))then {
    [self.ticker invalidate];
    __block NSInteger left = seconds;
    if (self.progress) self.progress(step, left);
    __weak typeof(self) weakSelf = self;
    self.ticker = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.token) { [timer invalidate]; return; }
        left--;
        if (left > 0) { if (self.progress) self.progress(step, left); return; }
        [timer invalidate];
        then();
    }];
}

- (void)count:(NSString *)key data:(NSData *)data {
    dispatch_block_t work = ^{
        if (!self.running || self.phase == 0) return;
        NSMutableDictionary *phaseStats = self.stats[@(self.phase)];
        if (!phaseStats) { phaseStats = [NSMutableDictionary dictionary]; self.stats[@(self.phase)] = phaseStats; }
        NSMutableDictionary *s = phaseStats[key];
        if (!s) {
            s = [@{ @"packets": @0, @"bytes": @0, @"min": @(NSIntegerMax), @"max": @0,
                    @"first": [self hex:data max:12] } mutableCopy];
            phaseStats[key] = s;
        }
        s[@"packets"] = @([s[@"packets"] integerValue] + 1);
        s[@"bytes"] = @([s[@"bytes"] integerValue] + (NSInteger)data.length);
        s[@"min"] = @(MIN([s[@"min"] integerValue], (NSInteger)data.length));
        s[@"max"] = @(MAX([s[@"max"] integerValue], (NSInteger)data.length));
    };
    if ([NSThread isMainThread]) work(); else dispatch_async(dispatch_get_main_queue(), work);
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

/// Todas las notificaciones de la app: se cuentan las que no son del sistema (las del SDK).
- (void)anyNotification:(NSNotification *)note {
    NSString *name = note.name;
    for (NSString *prefix in @[@"UI", @"NS", @"_", @"AV", @"kCF", @"com.apple", @"GlassesHub", @"ClaudeBridge", @"Lentes", @"CB", @"EA"]) {
        if ([name hasPrefix:prefix]) return;
    }
    NSMutableArray<NSData *> *datas = [NSMutableArray array];
    [self collectData:note.object into:datas depth:0];
    [self collectData:note.userInfo into:datas depth:0];
    NSMutableData *all = [NSMutableData data];
    for (NSData *d in datas) [all appendData:d];
    [self count:[@"SDK " stringByAppendingString:name] data:all];
}

#pragma mark Final

- (void)reportAccessories:(NSString *)title {
    NSArray *declared = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"UISupportedExternalAccessoryProtocols"] ?: @[];
    NSArray<EAAccessory *> *list = [EAAccessoryManager sharedAccessoryManager].connectedAccessories;
    [self line:[NSString stringWithFormat:@"\n%@: %lu accesorios visibles (la app declara: %@)", title, (unsigned long)list.count,
                declared.count ? [declared componentsJoinedByString:@", "] : @"ninguno"]];
    for (EAAccessory *a in list) {
        [self line:[NSString stringWithFormat:@"  · %@ — %@ %@ fw %@ — canales: %@", a.name, a.manufacturer, a.modelNumber,
                    a.firmwareRevision, a.protocolStrings.count ? [a.protocolStrings componentsJoinedByString:@", "] : @"ninguno"]];
    }
}

- (void)reportPhase:(NSInteger)phase title:(NSString *)title seconds:(NSInteger)seconds {
    NSDictionary<NSString *, NSMutableDictionary *> *phaseStats = self.stats[@(phase)];
    [self line:[NSString stringWithFormat:@"\n%@ (%ld s):", title, (long)seconds]];
    if (phaseStats.count == 0) { [self line:@"  No llegó nada."]; return; }
    NSArray *keys = [phaseStats keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"bytes"] compare:a[@"bytes"]];
    }];
    for (NSString *key in keys) {
        NSDictionary *s = phaseStats[key];
        NSInteger bytes = [s[@"bytes"] integerValue];
        [self line:[NSString stringWithFormat:@"  · %@: %@ paquetes, %ld bytes (%.0f bytes/s), tamaño %@–%@, empieza con: %@",
                    key, s[@"packets"], (long)bytes, (double)bytes / MAX(1, seconds), s[@"min"], s[@"max"], s[@"first"]]];
    }
}

/// La voz comprimida ocupa al menos ~1.000 bytes por segundo: si algún canal mandó eso, es candidato.
- (NSString *)verdict {
    for (NSNumber *phase in @[@(kPhaseButton), @(kPhaseSpeech)]) {
        NSInteger seconds = phase.integerValue == kPhaseButton ? 12 : 10;
        for (NSString *key in self.stats[phase]) {
            NSInteger bytes = [self.stats[phase][key][@"bytes"] integerValue];
            if ((double)bytes / seconds >= 800) {
                return [NSString stringWithFormat:@"\nRESULTADO: ¡llegaron muchos datos mientras hablabas por \"%@\"! Podría ser tu voz. Mándale este informe a Claude.", key];
            }
        }
    }
    return @"\nRESULTADO: no llegaron suficientes datos por Bluetooth LE como para ser voz. Si arriba aparece un accesorio iAP2 con canales, ese podría ser el camino.";
}

- (void)restore {
    [self.ticker invalidate];
    self.ticker = nil;
    self.phase = 0;
    if (self.observing) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:nil];
        self.observing = NO;
    }
    CBPeripheral *peripheral = self.peripheral;
    if (peripheral && peripheral.state == CBPeripheralStateConnected) {
        for (CBCharacteristic *c in self.enabledByProbe) [peripheral setNotifyValue:NO forCharacteristic:c];
    }
    [self.enabledByProbe removeAllObjects];
    // Devolver el delegado al SDK (los avisos de "dejar de escuchar" llegan después y se ignoran).
    AudioProbeDelegateProxy *proxy = self.proxy;
    if (peripheral && peripheral.delegate == (id)proxy) {
        id original = proxy.target;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (peripheral.delegate == (id)proxy) peripheral.delegate = original;
        });
    }
    self.proxy = nil;
    self.peripheral = nil;
    [ClaudeBridge shared].suspended = self.wasSuspended;
}

- (void)finish {
    if (!self.running) return;
    [self restore];
    [self reportPhase:kPhaseButton title:@"PASO 1 — botón de voz y contar" seconds:12];
    [self reportPhase:kPhaseSpeech title:@"PASO 2 — modo reconocimiento de voz y contar" seconds:10];
    [self reportAccessories:@"\niAP2 al terminar"];
    [self line:[self verdict]];
    self.running = NO;
    NSString *report = [self.report copy];
    for (NSString *l in [report componentsSeparatedByString:@"\n"]) {
        if (l.length) [[GlassesHub shared] logEvent:[@"Prueba audio: " stringByAppendingString:l]];
    }
    void (^done)(NSString *) = self.completion;
    self.completion = nil;
    self.progress = nil;
    if (done) done(report);
}

- (void)cancel {
    if (!self.running) return;
    self.token++;
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognitionStop success:^{} fail:^(NSInteger mode) {}];
    [self line:@"\nPrueba cancelada."];
    [self finish];
}

@end
