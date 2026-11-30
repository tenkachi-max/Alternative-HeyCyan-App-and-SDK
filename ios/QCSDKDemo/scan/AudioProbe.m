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
#import <AVFoundation/AVFoundation.h>

static const NSInteger kPhaseButton = 1;   // la persona aprieta el botón de voz y habla
static const NSInteger kPhaseSpeech = 2;   // modo "reconocimiento de voz" del SDK y habla
static const NSInteger kSpeechSeconds = 15;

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
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<NSData *> *> *speechPackets;  // paso 2, por canal
@property (nonatomic, strong, nullable) AVAudioPCMBuffer *capture;
@property (nonatomic, strong, nullable) AVAudioEngine *playEngine;
@property (nonatomic, strong, nullable) AVAudioPlayerNode *playNode;
// Mantener viva la voz y medir los tiempos (paso 2).
@property (nonatomic, strong, nullable) NSTimer *keepAlive;
@property (nonatomic, strong, nullable) NSDate *speechStart;
@property (nonatomic, strong, nullable) NSDate *lastAudioAt;
@property (nonatomic, strong, nullable) NSDate *lastReactivation;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *audioTimes;      // segundos desde que se pidió el modo
@property (nonatomic, strong) NSMutableArray<NSNumber *> *reactivationTimes;
@property (nonatomic, assign) NSInteger heartbeatsSent;
@property (nonatomic, assign) NSInteger heartbeatsOK;
@property (nonatomic, assign) NSInteger keepAliveTicks;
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
        _speechPackets = [NSMutableDictionary dictionary];
        _audioTimes = [NSMutableArray array];
        _reactivationTimes = [NSMutableArray array];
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
    [self.speechPackets removeAllObjects];
    [self.audioTimes removeAllObjects];
    [self.reactivationTimes removeAllObjects];
    self.heartbeatsSent = 0;
    self.heartbeatsOK = 0;
    self.keepAliveTicks = 0;
    self.lastAudioAt = nil;
    self.lastReactivation = nil;
    self.capture = nil;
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
    self.speechStart = [NSDate date];
    // Cada 0,5 s: latido de voz una vez por segundo y, si deja de llegar audio por 1 s, reactivar el modo.
    [self.keepAlive invalidate];
    self.keepAlive = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.token || self.phase != kPhaseSpeech) { [timer invalidate]; return; }
        [self keepVoiceAlive];
    }];
    [self countdown:@"Ahora, SIN apretar nada, cuenta en voz alta y despacio del 1 al 15." seconds:kSpeechSeconds token:t then:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.token) return;
        [self.keepAlive invalidate];
        self.keepAlive = nil;
        self.phase = 0;
        [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognitionStop success:^{} fail:^(NSInteger mode) {}];
        [self finish];
    }];
}

- (void)keepVoiceAlive {
    self.keepAliveTicks++;
    if (self.keepAliveTicks % 2 == 0) {
        self.heartbeatsSent++;
        __weak typeof(self) weakSelf = self;
        [QCSDKCmdCreator sendVoiceHeartbeatWithFinished:^(BOOL ok, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (ok) weakSelf.heartbeatsOK++; });
        }];
    }
    NSDate *now = [NSDate date];
    NSDate *reference = self.lastAudioAt ?: self.speechStart;
    BOOL silent = [now timeIntervalSinceDate:reference] > (self.lastAudioAt ? 1.0 : 2.0);
    BOOL recently = self.lastReactivation && [now timeIntervalSinceDate:self.lastReactivation] < 2.0;
    if (silent && !recently) {
        self.lastReactivation = now;
        [self.reactivationTimes addObject:@([now timeIntervalSinceDate:self.speechStart])];
        [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognition success:^{} fail:^(NSInteger mode) {}];
    }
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
        if (self.phase == kPhaseSpeech && [key hasPrefix:@"BLE "]) {
            const uint8_t *b = data.bytes;
            if (data.length >= 46 && b[0] == 0xBC && b[1] == 0x59) {  // paquete de voz
                self.lastAudioAt = [NSDate date];
                if (self.speechStart) [self.audioTimes addObject:@([self.lastAudioAt timeIntervalSinceDate:self.speechStart])];
            }
            NSMutableArray *list = self.speechPackets[key];
            if (!list) { list = [NSMutableArray array]; self.speechPackets[key] = list; }
            if (list.count < 3000) [list addObject:[data copy]];
        }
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

#pragma mark Análisis del audio

/// Lo que dice el primer byte de un paquete Opus (TOC): modo, ancho de banda y duración.
- (NSString *)describeTOC:(uint8_t)toc frameMs:(double *)frameMs frames:(NSInteger *)frames {
    NSInteger config = toc >> 3, code = toc & 3;
    NSString *mode, *band;
    double ms;
    if (config < 12) {
        mode = @"SILK";
        band = config < 4 ? @"8 kHz" : config < 8 ? @"12 kHz" : @"16 kHz";
        ms = ((double[]){10, 20, 40, 60})[config % 4];
    } else if (config < 16) {
        mode = @"híbrido";
        band = config < 14 ? @"24 kHz" : @"48 kHz";
        ms = (config % 2) ? 20 : 10;
    } else {
        mode = @"CELT";
        NSInteger b = (config - 16) / 4;
        band = @[@"8 kHz", @"16 kHz", @"24 kHz", @"48 kHz"][MIN(b, (NSInteger)3)];
        ms = ((double[]){2.5, 5, 10, 20})[config % 4];
    }
    NSInteger n = code == 0 ? 1 : (code == 3 ? 0 : 2);  // 0 = el número viene en el byte siguiente
    if (frameMs) *frameMs = ms;
    if (frames) *frames = n;
    NSString *count = n ? [NSString stringWithFormat:@"%ld trozo(s) por paquete", (long)n] : @"varios trozos por paquete";
    return [NSString stringWithFormat:@"Opus %@, %@, %.1f ms por trozo, %@, %@", mode, band, ms,
            count, (toc & 4) ? @"estéreo" : @"mono"];
}

- (void)analyzeSpeech {
    NSString *key = nil;
    for (NSString *k in self.speechPackets) {
        if (!key || self.speechPackets[k].count > self.speechPackets[key].count) key = k;
    }
    NSArray<NSData *> *packets = key ? self.speechPackets[key] : @[];
    if (packets.count < 20) { [self line:@"\nANÁLISIS: muy pocos paquetes para analizar."]; return; }
    [self line:[NSString stringWithFormat:@"\nANÁLISIS de %@: %lu paquetes", key, (unsigned long)packets.count]];

    // Tamaños más comunes.
    NSCountedSet *sizes = [NSCountedSet set];
    for (NSData *d in packets) [sizes addObject:@(d.length)];
    NSArray *sortedSizes = [sizes.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [@([sizes countForObject:b]) compare:@([sizes countForObject:a])];
    }];
    NSMutableArray *sizeText = [NSMutableArray array];
    for (NSNumber *n in [sortedSizes subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)4, sortedSizes.count))]) {
        [sizeText addObject:[NSString stringWithFormat:@"%@ bytes ×%lu", n, (unsigned long)[sizes countForObject:n]]];
    }
    [self line:[@"Tamaños: " stringByAppendingString:[sizeText componentsJoinedByString:@", "]]];
    NSUInteger mainSize = [sortedSizes.firstObject unsignedIntegerValue];
    NSMutableArray<NSData *> *main = [NSMutableArray array];
    for (NSData *d in packets) if (d.length == mainSize) [main addObject:d];

    // Qué bytes se repiten en todos los paquetes principales (cabecera fija y, si es Opus, el TOC).
    NSInteger payloadOffset = -1;
    NSMutableArray *byteText = [NSMutableArray array];
    for (NSUInteger i = 0; i < MIN(mainSize, (NSUInteger)12); i++) {
        NSCountedSet *values = [NSCountedSet set];
        for (NSData *d in main) [values addObject:@(((const uint8_t *)d.bytes)[i])];
        NSNumber *top = nil;
        for (NSNumber *v in values) if (!top || [values countForObject:v] > [values countForObject:top]) top = v;
        double share = (double)[values countForObject:top] / main.count;
        [byteText addObject:[NSString stringWithFormat:@"%lu:%02x(%.0f%%)", (unsigned long)i, top.unsignedCharValue, share * 100]];
        // El TOC de Opus: el primer byte fijo después de bytes que cambian (la cabecera trae un CRC).
        if (payloadOffset < 0 && i >= 4 && share >= 0.7) {
            double prevShare = 0;
            NSCountedSet *prev = [NSCountedSet set];
            for (NSData *d in main) [prev addObject:@(((const uint8_t *)d.bytes)[i - 1])];
            for (NSNumber *v in prev) prevShare = MAX(prevShare, (double)[prev countForObject:v] / main.count);
            if (prevShare < 0.7) payloadOffset = (NSInteger)i;
        }
    }
    [self line:[@"Bytes fijos (posición:valor): " stringByAppendingString:[byteText componentsJoinedByString:@" "]]];
    if (payloadOffset < 0) payloadOffset = 6;
    if ((NSUInteger)payloadOffset >= mainSize) {
        [self line:@"Los paquetes son demasiado cortos para traer voz."];
        [self saveDump:packets key:key];
        return;
    }
    uint8_t toc = ((const uint8_t *)main.firstObject.bytes)[payloadOffset];
    double frameMs = 20;
    NSInteger frames = 1;
    NSString *tocText = [self describeTOC:toc frameMs:&frameMs frames:&frames];
    [self line:[NSString stringWithFormat:@"Voz desde el byte %ld (TOC %02x): %@", (long)payloadOffset, toc, tocText]];

    // Los primeros paquetes completos, para estudiarlos.
    [self line:@"Primeros paquetes:"];
    for (NSUInteger i = 0; i < MIN((NSUInteger)24, packets.count); i++) {
        [self line:[NSString stringWithFormat:@"  %02lu %@", (unsigned long)i, [self hex:packets[i] max:64]]];
    }
    [self saveDump:packets key:key];

    // Decodificar como Opus y medir el volumen.
    NSMutableArray<NSData *> *payloads = [NSMutableArray array];
    for (NSData *d in main) [payloads addObject:[d subdataWithRange:NSMakeRange(payloadOffset, d.length - payloadOffset)]];
    NSString *error = nil;
    UInt32 fpp = (UInt32)(frameMs * 16 * MAX((NSInteger)1, frames));
    AVAudioPCMBuffer *pcm = [self decodeOpus:payloads framesPerPacket:fpp error:&error];
    if (!pcm) {
        [self line:[NSString stringWithFormat:@"Decodificar como Opus: falló (%@)", error ?: @"?"]];
        return;
    }
    float peak = 0;
    double sum = 0;
    float *samples = pcm.floatChannelData[0];
    for (AVAudioFrameCount i = 0; i < pcm.frameLength; i++) { peak = MAX(peak, fabsf(samples[i])); sum += samples[i] * samples[i]; }
    double rms = pcm.frameLength ? sqrt(sum / pcm.frameLength) : 0;
    [self line:[NSString stringWithFormat:@"Decodificar como Opus: %.1f s de audio, nivel máximo %.0f%%, promedio %.1f%%",
                pcm.frameLength / pcm.format.sampleRate, peak * 100, rms * 100]];
    if (peak > 0.001) {
        float gain = MIN(0.9f / peak, 20.0f);  // subir el volumen para escucharlo bien
        for (AVAudioFrameCount i = 0; i < pcm.frameLength; i++) samples[i] *= gain;
    }
    self.capture = pcm;
    [self line:@"Toca \"Escuchar lo grabado\": si oyes tu voz contando, ¡los lentes mandan la voz como datos!"];
}

- (void)saveDump:(NSArray<NSData *> *)packets key:(NSString *)key {
    NSMutableString *dump = [NSMutableString stringWithFormat:@"# %@ — %lu paquetes\n", key, (unsigned long)packets.count];
    for (NSData *d in packets) { [dump appendString:[self hex:d max:d.length]]; [dump appendString:@"\n"]; }
    NSURL *docs = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [dump writeToURL:[docs URLByAppendingPathComponent:@"prueba_audio.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

/// Decodifica paquetes Opus sueltos (sin contenedor) a audio de 16 kHz mono.
- (nullable AVAudioPCMBuffer *)decodeOpus:(NSArray<NSData *> *)payloads framesPerPacket:(UInt32)fpp error:(NSString **)errorText {
    AudioStreamBasicDescription asbd = {0};
    asbd.mSampleRate = 16000;
    asbd.mFormatID = kAudioFormatOpus;
    asbd.mChannelsPerFrame = 1;
    asbd.mFramesPerPacket = fpp ?: 320;
    AVAudioFormat *inFormat = [[AVAudioFormat alloc] initWithStreamDescription:&asbd];
    AVAudioFormat *outFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:16000 channels:1 interleaved:NO];
    AVAudioConverter *converter = inFormat && outFormat ? [[AVAudioConverter alloc] initFromFormat:inFormat toFormat:outFormat] : nil;
    if (!converter) { if (errorText) *errorText = @"iOS no aceptó el formato Opus"; return nil; }

    NSMutableData *all = [NSMutableData data];
    NSInteger failures = 0;
    NSString *lastError = nil;
    for (NSData *payload in payloads) {
        AVAudioCompressedBuffer *packet = [[AVAudioCompressedBuffer alloc] initWithFormat:inFormat packetCapacity:1 maximumPacketSize:payload.length];
        memcpy(packet.data, payload.bytes, payload.length);
        packet.byteLength = (UInt32)payload.length;
        packet.packetCount = 1;
        packet.packetDescriptions[0].mStartOffset = 0;
        packet.packetDescriptions[0].mDataByteSize = (UInt32)payload.length;
        packet.packetDescriptions[0].mVariableFramesInPacket = 0;
        AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:outFormat frameCapacity:1920];
        __block BOOL given = NO;
        NSError *err = nil;
        AVAudioConverterOutputStatus status = [converter convertToBuffer:out error:&err withInputFromBlock:
            ^AVAudioBuffer *(AVAudioPacketCount count, AVAudioConverterInputStatus *inputStatus) {
                if (given) { *inputStatus = AVAudioConverterInputStatus_NoDataNow; return nil; }
                given = YES;
                *inputStatus = AVAudioConverterInputStatus_HaveData;
                return packet;
            }];
        if (status == AVAudioConverterOutputStatus_Error) {
            failures++;
            lastError = err.localizedDescription ?: [NSString stringWithFormat:@"código %ld", (long)err.code];
            continue;
        }
        if (out.frameLength) [all appendBytes:out.floatChannelData[0] length:out.frameLength * sizeof(float)];
    }
    AVAudioFrameCount total = (AVAudioFrameCount)(all.length / sizeof(float));
    if (total == 0) {
        if (errorText) *errorText = [NSString stringWithFormat:@"%ld de %lu paquetes con error: %@", (long)failures,
                                     (unsigned long)payloads.count, lastError ?: @"sin audio"];
        return nil;
    }
    if (failures) [self line:[NSString stringWithFormat:@"(%ld paquetes no se pudieron decodificar: %@)", (long)failures, lastError]];
    AVAudioPCMBuffer *pcm = [[AVAudioPCMBuffer alloc] initWithPCMFormat:outFormat frameCapacity:total];
    memcpy(pcm.floatChannelData[0], all.bytes, all.length);
    pcm.frameLength = total;
    return pcm;
}

- (BOOL)hasCapture { return self.capture != nil; }

- (void)playLastCapture {
    AVAudioPCMBuffer *pcm = self.capture;
    if (!pcm || self.running) return;
    [self.playNode stop];
    [self.playEngine stop];
    NSError *error = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&error];
    [session setActive:YES error:&error];
    AVAudioEngine *engine = [[AVAudioEngine alloc] init];
    AVAudioPlayerNode *node = [[AVAudioPlayerNode alloc] init];
    [engine attachNode:node];
    [engine connect:node to:engine.mainMixerNode format:pcm.format];
    if (![engine startAndReturnError:&error]) {
        [[GlassesHub shared] logEvent:[NSString stringWithFormat:@"Prueba audio: no se pudo reproducir (%@)", error.localizedDescription]];
        return;
    }
    self.playEngine = engine;
    self.playNode = node;
    [node scheduleBuffer:pcm completionHandler:nil];
    [node play];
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
        NSInteger seconds = phase.integerValue == kPhaseButton ? 12 : kSpeechSeconds;
        for (NSString *key in self.stats[phase]) {
            NSInteger bytes = [self.stats[phase][key][@"bytes"] integerValue];
            if ((double)bytes / seconds >= 800) {
                return [NSString stringWithFormat:@"\nRESULTADO: ¡llegaron muchos datos mientras hablabas por \"%@\"! Podría ser tu voz. Mándale este informe a Claude.", key];
            }
        }
    }
    return @"\nRESULTADO: no llegaron suficientes datos por Bluetooth LE como para ser voz. Si arriba aparece un accesorio iAP2 con canales, ese podría ser el camino.";
}

/// Cuántos paquetes de voz llegaron cada segundo, huecos y si hizo falta reactivar el modo.
- (void)reportTiming {
    [self line:@"\nTIEMPOS DEL PASO 2 (cada paquete de voz son 20 ms; lo normal serían 50 por segundo):"];
    [self line:[NSString stringWithFormat:@"Latidos de voz enviados: %ld (respondieron bien: %ld)", (long)self.heartbeatsSent, (long)self.heartbeatsOK]];
    NSMutableArray *re = [NSMutableArray array];
    for (NSNumber *n in self.reactivationTimes) [re addObject:[NSString stringWithFormat:@"%.1f s", n.doubleValue]];
    [self line:[NSString stringWithFormat:@"Reactivaciones del modo (1 s sin audio): %lu%@", (unsigned long)re.count,
                re.count ? [@" — en " stringByAppendingString:[re componentsJoinedByString:@", "]] : @""]];
    if (self.audioTimes.count == 0) { [self line:@"No llegaron paquetes de voz."]; return; }
    [self line:[NSString stringWithFormat:@"Primer paquete de voz: %.2f s después de pedir el modo. Último: %.2f s.",
                self.audioTimes.firstObject.doubleValue, self.audioTimes.lastObject.doubleValue]];
    NSInteger perSecond[32] = {0};
    NSInteger gaps = 0;
    double longestGap = 0, previous = -1;
    for (NSNumber *n in self.audioTimes) {
        double time = n.doubleValue;
        NSInteger second = (NSInteger)time;
        if (second >= 0 && second < 32) perSecond[second]++;
        if (previous >= 0) {
            double gap = time - previous;
            if (gap > 0.1) gaps++;
            longestGap = MAX(longestGap, gap);
        }
        previous = time;
    }
    NSMutableArray *timeline = [NSMutableArray array];
    for (NSInteger i = 0; i < MIN((NSInteger)32, kSpeechSeconds + 1); i++) {
        [timeline addObject:[NSString stringWithFormat:@"%ld:%ld", (long)i, (long)perSecond[i]]];
    }
    [self line:[@"Paquetes por segundo (segundo:cantidad): " stringByAppendingString:[timeline componentsJoinedByString:@" "]]];
    [self line:[NSString stringWithFormat:@"Huecos de más de 0,1 s: %ld. El más largo: %.2f s.", (long)gaps, longestGap]];
}

- (void)restore {
    [self.keepAlive invalidate];
    self.keepAlive = nil;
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
    [self reportPhase:kPhaseSpeech title:@"PASO 2 — modo reconocimiento de voz y contar" seconds:kSpeechSeconds];
    [self reportTiming];
    [self analyzeSpeech];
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
