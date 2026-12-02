//
//  GlassesHub.m
//

#import "GlassesHub.h"
#import "ClaudeBridge.h"
#import "GlassesLocator.h"
#import <QCSDK/QCSDKManager.h>
#import <QCSDK/QCSDKCmdCreator.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <QCSDK/QCVolumeInfoModel.h>

static NSString * const kAIPhotoQualityKey = @"GlassesAIPhotoQuality";

/// CRC-16/MODBUS de los datos: el control que llevan los paquetes `bc …` de los lentes.
static uint16_t GlassesCRC16(const uint8_t *bytes, NSUInteger length) {
    uint16_t crc = 0xFFFF;
    for (NSUInteger i = 0; i < length; i++) {
        crc ^= bytes[i];
        for (int bit = 0; bit < 8; bit++) crc = (crc & 1) ? (crc >> 1) ^ 0xA001 : crc >> 1;
    }
    return crc;
}

NSString * const GlassesHubDidChangeNotification = @"GlassesHubDidChangeNotification";
NSString * const GlassesHubNewRecordingNotification = @"GlassesHubNewRecordingNotification";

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
@property (nonatomic, assign) BOOL thumbnailInFlight;
@property (nonatomic, assign) NSInteger photoChunks;       // trozos 0x71/0x72 desde el último "foto lista"
@property (nonatomic, strong) NSDate *firstChunkAt;
@property (nonatomic, strong) NSDate *lastChunkAt;
@property (nonatomic, assign) BOOL slowPhotoLogged;
@property (nonatomic, strong) NSDate *aiPhotoRequestedAt;
@property (nonatomic, strong) NSDate *lastPhotoFailedAt;
@property (nonatomic, strong, nullable) NSDate *silentPhotoRequestedAt;  // foto de ajuste en curso
@property (nonatomic, strong, nullable) NSDate *lastSilentPhotoAt;       // llegó la foto de ajuste
// Calibración: combinaciones pendientes y resultados.
@property (nonatomic, assign) BOOL calibrating;
@property (nonatomic, strong) NSMutableArray<NSArray<NSNumber *> *> *calibrationQueue;
@property (nonatomic, strong) NSMutableArray<NSString *> *calibrationResults;
@property (nonatomic, strong, nullable) NSArray<NSNumber *> *calibrationCurrent;
@property (nonatomic, strong, nullable) NSDate *calibrationStepAt;
@property (nonatomic, assign) NSUInteger calibrationStep;
@property (nonatomic, copy, nullable) void (^calibrationCompletion)(NSString *summary);
@property (nonatomic, assign) NSInteger calibrationRetries;
@property (nonatomic, strong, nullable) NSDate *glassesBusyUntil;   // los lentes rechazaron una foto (modo voz)
@property (nonatomic, assign, readwrite) NSInteger photoCount;
@property (nonatomic, assign, readwrite) NSInteger videoCount;
@property (nonatomic, assign, readwrite) NSInteger audioCount;
@property (nonatomic, assign, readwrite) BOOL recordingVideo;
- (void)notify;
- (void)addLog:(NSString *)line;
- (NSString *)hex:(NSData *)data;
- (void)collectData:(id)obj into:(NSMutableArray<NSData *> *)out depth:(NSInteger)depth;
- (NSString *)handleReportType:(NSInteger)type report:(NSDictionary *)report;
- (NSData *)jpegFrom:(NSData *)data;
- (void)checkPhotoArrivedAttempt:(NSInteger)attempt;
- (void)photoChunkArrived;
- (NSString *)transferSummary;
- (BOOL)isCompleteJPEG:(NSData *)data;
- (BOOL)sendCommand:(uint8_t)command payload:(NSData *)payload;
- (void)sdkTakeAIPhoto;
- (void)requestThumbnail:(NSInteger)index;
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
        // Al volver a la app, leer la batería (si no, no se veía hasta usar alguna función).
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appBecameActive)
                                                     name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    return self;
}

#pragma mark - Señales de los lentes (botón de IA, foto lista)

- (NSArray<NSString *> *)eventLog { return [self.log copy]; }

- (void)clearEventLog {
    [self.log removeAllObjects];
    [self notify];
}

- (void)logEvent:(NSString *)line { [self addLog:line]; }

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
        if (type == 0x71 || type == 0x72) {
            // Trozos de imagen: no se anotan uno por uno (demasiado ruido), solo se cuentan.
            dispatch_async(dispatch_get_main_queue(), ^{ [self photoChunkArrived]; });
            return;
        }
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
        [self checkModeReply:d];
        [self addLog:[NSString stringWithFormat:@"%@ | %@", name, [self hex:d]]];
    }
}

- (NSInteger)photoChunkCount { return self.photoChunks; }

- (NSTimeInterval)secondsSinceLastPhotoChunk {
    if (self.photoChunks == 0 || !self.lastChunkAt) return -1;
    return [[NSDate date] timeIntervalSinceDate:self.lastChunkAt];
}

/// Respuesta de los lentes al cambio de modo: `bc 41 … 02 01 <modo> <ok> <modo actual>`. "ff" es
/// aceptado; "00" es rechazado porque están en otro modo (probado: después de cada foto de IA los
/// lentes pasan solos al modo voz (7) unos segundos y rechazan la siguiente foto con "00 07").
- (void)checkModeReply:(NSData *)d {
    const uint8_t *b = d.bytes;
    if (d.length < 11 || b[0] != 0xBC || b[1] != 0x41 || b[6] != 0x02 || b[7] != 0x01) return;
    if (b[8] != 0x06 || b[9] != 0x00) return;  // solo nos interesa "foto de IA rechazada"
    uint8_t current = b[10];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.glassesBusyUntil = [NSDate dateWithTimeIntervalSinceNow:4];
        [self addLog:[NSString stringWithFormat:@"Los lentes rechazaron la foto: están en el modo %d (voz)", current]];
        if (self.calibrating && self.calibrationCurrent && self.calibrationRetries < 3) {
            self.calibrationRetries++;
            NSArray<NSNumber *> *combo = self.calibrationCurrent;
            self.calibrationCurrent = nil;
            [self.calibrationQueue insertObject:combo atIndex:0];
            [self addLog:@"Calibración: se repite en 4 s"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self calibrationNext];
            });
        }
    });
}

- (void)photoChunkArrived {
    NSDate *now = [NSDate date];
    if (self.photoChunks == 0) self.firstChunkAt = now;
    self.photoChunks++;
    self.lastChunkAt = now;
}

/// "37 trozos en 6.1 s" (o "sin trozos"), para el registro.
- (NSString *)transferSummary {
    NSString *mic = [ClaudeBridge micSourceName];
    if (self.photoChunks == 0 || !self.firstChunkAt) return [NSString stringWithFormat:@"sin trozos; %@", mic];
    return [NSString stringWithFormat:@"%ld trozos en %.1f s; %@", (long)self.photoChunks,
            [self.lastChunkAt timeIntervalSinceDate:self.firstChunkAt], mic];
}

/// Empieza con FF D8 y tiene FF D9 al final (se aceptan unos bytes de relleno después).
- (BOOL)isCompleteJPEG:(NSData *)data {
    if (data.length < 4) return NO;
    const uint8_t *b = data.bytes;
    if (b[0] != 0xFF || b[1] != 0xD8) return NO;
    NSUInteger from = data.length > 64 ? data.length - 64 : 2;
    for (NSUInteger i = data.length - 2; i + 1 > from; i--) {
        if (b[i] == 0xFF && b[i + 1] == 0xD9) return YES;
        if (i == 0) break;
    }
    return NO;
}

/// Revisa cada 2 s si llegó la foto. Mientras sigan llegando trozos, espera (pedir otra foto a
/// mitad de una transferencia mezcla los datos). Solo si la transferencia se detuvo, pide otra.
- (void)checkPhotoArrivedAttempt:(NSInteger)attempt {
    BOOL arrived = self.lastImageAt && [self.lastImageAt timeIntervalSinceDate:self.lastPhotoReady] > -0.5;
    if (arrived) return;
    NSTimeInterval sinceReady = [[NSDate date] timeIntervalSinceDate:self.lastPhotoReady];
    BOOL flowing = self.lastChunkAt && [self.lastChunkAt timeIntervalSinceDate:self.lastPhotoReady] > -0.5 &&
                   [[NSDate date] timeIntervalSinceDate:self.lastChunkAt] < 3.5;
    __weak typeof(self) weakSelf = self;
    void (^again)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf checkPhotoArrivedAttempt:attempt + 1];
        });
    };
    if (self.thumbnailInFlight || flowing) {
        if (flowing && sinceReady > 8 && !self.slowPhotoLogged) {
            self.slowPhotoLogged = YES;
            [self addLog:[NSString stringWithFormat:@"La foto viene lenta (%@)", [self transferSummary]]];
        }
        if (attempt < 25) again();  // hasta unos 50 s en total (las fotos grandes tardan)
        else [self addLog:[NSString stringWithFormat:@"La foto no terminó de llegar (%@)", [self transferSummary]]];
        return;
    }
    if (sinceReady < 10) { again(); return; }  // todavía no empieza: darle unos segundos
    if (self.photoChunks > 0) {
        // Empezó a llegar y se detuvo (por ejemplo, porque se empezó a escuchar por datos): pedir
        // otra foto ahora solo enredaría la conversación en curso.
        [self addLog:[NSString stringWithFormat:@"La foto se detuvo a medias (%@)", [self transferSummary]]];
        return;
    }
    BOOL recentlyRequested = self.lastAutoPhotoRequest && [[NSDate date] timeIntervalSinceDate:self.lastAutoPhotoRequest] < 15;
    if (recentlyRequested) {
        [self addLog:[NSString stringWithFormat:@"La foto no llegó (%@)", [self transferSummary]]];
        return;
    }
    self.lastAutoPhotoRequest = [NSDate date];
    [self addLog:[NSString stringWithFormat:@"La foto se detuvo (%@): pidiendo una foto de IA", [self transferSummary]]];
    [self takeAIPhoto];
}

/// Algunas respuestas traen una cabecera antes del JPEG: recortar desde FF D8.
- (NSData *)jpegFrom:(NSData *)data {
    if (data.length < 4) return data;
    const uint8_t *b = data.bytes;
    if (b[0] == 0xFF && b[1] == 0xD8) return data;
    for (NSUInteger i = 0; i + 1 < MIN(data.length, (NSUInteger)256); i++) {
        if (b[i] == 0xFF && b[i + 1] == 0xD8) return [data subdataWithRange:NSMakeRange(i, data.length - i)];
    }
    return data;
}

- (NSString *)handleReportType:(NSInteger)type report:(NSDictionary *)report {
    if (type == 3) {
        // Algunos lentes mandan también el "soltar" (valor 0): solo reaccionamos a la activación.
        id value = report[@"value"] ?: report[@"state"] ?: report[@"status"];
        if (value && [value respondsToSelector:@selector(integerValue)] && [value integerValue] == 0) return @"botón de IA (fin)";
        if ([self silentPhotoActive] ||
            (self.lastSilentPhotoAt && [[NSDate date] timeIntervalSinceDate:self.lastSilentPhotoAt] < 4)) {
            return @"botón automático de la foto de ajuste (se ignora)";
        }
        // Solo se filtran avisos duplicados casi simultáneos: con 2,5 s, apretar para terminar y de
        // nuevo para empezar otra conversación se ignoraba.
        if (self.lastVoiceTrigger && [[NSDate date] timeIntervalSinceDate:self.lastVoiceTrigger] < 1.0) return @"botón de IA (repetido)";
        self.lastVoiceTrigger = [NSDate date];
        dispatch_async(dispatch_get_main_queue(), ^{ [[ClaudeBridge shared] askWithoutImage]; });
        return @"BOTÓN DE VOZ";
    }
    if (type == 5) {
        // Batería: llega sola cada cierto rato. Antes solo se leía al conectar (y si esa lectura
        // fallaba, la app no mostraba la batería).
        id value = report[@"value"];
        id charging = report[@"charging"];
        if ([value respondsToSelector:@selector(integerValue)]) {
            NSInteger level = [value integerValue];
            BOOL isCharging = [charging respondsToSelector:@selector(boolValue)] && [charging boolValue];
            if (level >= 0 && level <= 100) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.battery = level;
                    self.charging = isCharging;
                    [self notify];
                });
            }
        }
        return @"";
    }
    if (type == 2) {
        NSInteger count = [report[@"count"] respondsToSelector:@selector(integerValue)] ? [report[@"count"] integerValue] : -1;
        NSInteger reportIndex = [report[@"index"] respondsToSelector:@selector(integerValue)] ? [report[@"index"] integerValue] : 0;
        if (count == 0 || reportIndex == 511) {
            // Los lentes no pudieron sacar la foto (pasa con calidades sobre 5): llega varias veces
            // "foto lista" con índice 511 y 0 bytes. No es una foto: no esperar ni pedir miniatura.
            // Si la pidió la app, el respaldo de takeAIPhoto la vuelve a pedir como antes.
            BOOL repeated = self.lastPhotoFailedAt && [[NSDate date] timeIntervalSinceDate:self.lastPhotoFailedAt] < 3;
            self.lastPhotoFailedAt = [NSDate date];
            if (repeated) return @"foto fallida (repetido)";
            [self addLog:@"Los lentes no pudieron sacar la foto (0 bytes)"];
            if (self.calibrating) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self calibrationStepDone:@"los lentes no sacaron la foto"]; });
            }
            return @"FOTO FALLIDA";
        }
        if (self.lastPhotoReady && [[NSDate date] timeIntervalSinceDate:self.lastPhotoReady] < 1.0) return @"foto lista (repetido)";
        self.lastPhotoReady = [NSDate date];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.photoChunks = 0;
            self.firstChunkAt = nil;
            self.slowPhotoLogged = NO;
        });
        if ([self silentPhotoActive]) return @"FOTO DE AJUSTE";  // no se le pregunta a la IA
        // Empieza a escucharte de inmediato mientras la foto se transfiere.
        [[ClaudeBridge shared] photoIncoming];

        NSInteger index = reportIndex;
        if (index != 1) {
            // Foto del gesto de los lentes: el SDK la transfiere solo (unos 30 trozos en 5-6 s).
            // Pedirla además con getThumbnail mientras llega abre una segunda transferencia y la
            // foto llega mezclada (franjas, partes repetidas). Solo se pide si no empezó a llegar.
            NSDate *ready = self.lastPhotoReady;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (self.lastPhotoReady != ready || self.thumbnailInFlight) return;  // llegó otro aviso o ya se pidió
                BOOL arrived = self.lastImageAt && [self.lastImageAt timeIntervalSinceDate:ready] > -0.5;
                if (arrived || self.photoChunks > 0) return;  // ya viene en camino: no interrumpir
                [self addLog:@"La foto del gesto no empezó a llegar: se pide la miniatura"];
                [self requestThumbnail:index];
            });
        }
        // Respaldo: si la foto no llega, pedir una nueva, pero nunca mientras otra se está transfiriendo
        // (dos transferencias a la vez mezclan los datos y la foto llega con franjas).
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self checkPhotoArrivedAttempt:0];
        });
        return @"FOTO LISTA";
    }
    return @"";
}

/// Pide la miniatura de una foto del gesto (una sola a la vez).
- (void)requestThumbnail:(NSInteger)index {
    if (self.thumbnailInFlight) return;
    self.thumbnailInFlight = YES;
    NSDate *requestedAt = [NSDate date];
    // Si el SDK nunca contesta, no quedar bloqueados: las siguientes fotos no se pedirían.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.thumbnailInFlight && [[NSDate date] timeIntervalSinceDate:requestedAt] >= 14.5) {
            self.thumbnailInFlight = NO;
            [self addLog:@"La miniatura no respondió en 15 s"];
        }
    });
    [QCSDKCmdCreator getThumbnail:index success:^(NSData *data, NSInteger w, NSInteger h) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.thumbnailInFlight = NO;
            NSData *jpeg = [self jpegFrom:data];
            BOOL complete = [self isCompleteJPEG:jpeg];
            [self addLog:[NSString stringWithFormat:@"Miniatura recibida %ldx%ld (%lu bytes)%@", (long)w, (long)h,
                          (unsigned long)jpeg.length, complete ? @"" : @" INCOMPLETA"]];
            if (jpeg.length && complete) {
                self.lastImageAt = [NSDate date];
                [[ClaudeBridge shared] handleGlassesImage:jpeg];
            }
        });
    } fail:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            self.thumbnailInFlight = NO;
            [self addLog:@"No se pudo descargar la miniatura"];
        });
    }];
}

#pragma mark - Palabra de activación ("Hey Cyan")

- (void)fetchVoiceWakeup:(void (^)(NSInteger))completion {
    if (self.state != QCStateConnected) { completion(-1); return; }
    [QCSDKCmdCreator getVoiceWakeupWithFinished:^(BOOL success, NSError *error, id result) {
        NSInteger state = -1;
        if (success && [result respondsToSelector:@selector(integerValue)]) state = [result integerValue] ? 1 : 0;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(state); });
    }];
}

- (void)setVoiceWakeupOn:(BOOL)on completion:(void (^)(BOOL))completion {
    if (self.state != QCStateConnected) { completion(NO); return; }
    [QCSDKCmdCreator setVoiceWakeup:on finished:^(BOOL success, NSError *error, id result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self addLog:[NSString stringWithFormat:@"\"Hey Cyan\" %@: %@", on ? @"activado" : @"desactivado", success ? @"listo" : @"falló"]];
            completion(success);
        });
    }];
}

#pragma mark - Probar funciones de los lentes

- (NSString *)describe:(id)result {
    if (!result) return @"(sin datos)";
    if ([result isKindOfClass:[QCVolumeInfoModel class]]) {
        QCVolumeInfoModel *v = result;
        return [NSString stringWithFormat:@"música %ld (%ld–%ld), llamada %ld (%ld–%ld), sistema %ld (%ld–%ld), modo %ld",
                (long)v.musicCurrent, (long)v.musicMin, (long)v.musicMax, (long)v.callCurrent, (long)v.callMin, (long)v.callMax,
                (long)v.systemCurrent, (long)v.systemMin, (long)v.systemMax, (long)v.mode];
    }
    NSString *d = [result description];
    d = [d stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return d.length > 300 ? [[d substringToIndex:300] stringByAppendingString:@"…"] : d;
}

- (void)runFeatureTest:(NSString *)name completion:(void (^)(NSString *))completion {
    void (^done)(NSString *) = ^(NSString *text) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self addLog:[NSString stringWithFormat:@"Prueba %@: %@", name, text]];
            completion(text);
        });
    };
    if (self.state != QCStateConnected) { done(@"Los lentes no están conectados."); return; }
    void (^ok)(BOOL, NSError *, id) = ^(BOOL success, NSError *error, id result) {
        done([NSString stringWithFormat:@"%@ — %@", success ? @"respondió" : @"falló",
              error ? error.localizedDescription : [self describe:result]]);
    };
    void (^okSimple)(BOOL, NSError *) = ^(BOOL success, NSError *error) {
        done(success ? @"respondió" : [NSString stringWithFormat:@"falló — %@", error.localizedDescription ?: @"?"]);
    };
    if ([name isEqualToString:@"sonar"]) {
        [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeFindDevice success:^{ done(@"orden enviada: ¿sonaron los lentes?"); }
                                  fail:^(NSInteger mode) { done([NSString stringWithFormat:@"falló (modo actual %ld)", (long)mode]); }];
    } else if ([name isEqualToString:@"activacion_estado"]) {
        [QCSDKCmdCreator getVoiceWakeupWithFinished:ok];
    } else if ([name isEqualToString:@"activacion_on"] || [name isEqualToString:@"activacion_off"]) {
        [QCSDKCmdCreator setVoiceWakeup:[name hasSuffix:@"on"] finished:ok];
    } else if ([name isEqualToString:@"uso_estado"]) {
        [QCSDKCmdCreator getWearingDetectionWithFinished:ok];
    } else if ([name isEqualToString:@"uso_on"] || [name isEqualToString:@"uso_off"]) {
        [QCSDKCmdCreator setWearingDetection:[name hasSuffix:@"on"] finished:ok];
    } else if ([name isEqualToString:@"volumen"]) {
        [QCSDKCmdCreator getVolumeWithFinished:ok];
    } else if ([name isEqualToString:@"volumen_subir"] || [name isEqualToString:@"volumen_bajar"]) {
        NSInteger step = [name hasSuffix:@"subir"] ? 1 : -1;
        [QCSDKCmdCreator getVolumeWithFinished:^(BOOL success, NSError *error, id result) {
            if (![result isKindOfClass:[QCVolumeInfoModel class]]) { ok(success, error, result); return; }
            QCVolumeInfoModel *v = result;
            v.musicCurrent = MAX(v.musicMin, MIN(v.musicMax, v.musicCurrent + step));
            v.mode = QCVolumeModeMusic;
            [QCSDKCmdCreator setVolume:v finished:ok];
        }];
    } else if ([name isEqualToString:@"ia_pensando"]) {
        [QCSDKCmdCreator setAISpeekModel:QGAISpeakModeThinkingStart finished:okSimple];
    } else if ([name isEqualToString:@"ia_hablando"]) {
        [QCSDKCmdCreator setAISpeekModel:QGAISpeakModeStart finished:okSimple];
    } else if ([name isEqualToString:@"ia_detener"]) {
        [QCSDKCmdCreator setAISpeekModel:QGAISpeakModeThinkingStop finished:^(BOOL a, NSError *e) {
            [QCSDKCmdCreator setAISpeekModel:QGAISpeakModeStop finished:okSimple];
        }];
    } else if ([name isEqualToString:@"config"]) {
        [QCSDKCmdCreator getDeviceConfigWithFinished:ok];
    } else if ([name isEqualToString:@"version"]) {
        [QCSDKCmdCreator getDeviceVersionInfoSuccess:^(NSString *a, NSString *b, NSString *c, NSString *d) {
            done([NSString stringWithFormat:@"hardware %@ · firmware %@ · %@ · %@", a, b, c, d]);
        } fail:^{ done(@"falló"); }];
    } else {
        done(@"prueba desconocida");
    }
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
        dispatch_async(dispatch_get_main_queue(), ^{
            if (battery < 0 || battery > 100) return;
            self.battery = battery;
            self.charging = charging;
            [self notify];
        });
    } fail:^{}];
}

/// Pide la batería hasta que llegue: al abrir la app la primera lectura (1 s después de conectar)
/// a veces no responde y la batería no aparecía hasta que los lentes mandaban su reporte solos,
/// lo que pasa después de usar alguna función. Reintenta a los 2, 4, 8, 15 y 30 s.
- (void)ensureBatteryAttempt:(NSInteger)attempt {
    if (self.state != QCStateConnected || self.battery >= 0) return;
    NSArray<NSNumber *> *delays = @[@2, @4, @8, @15, @30];
    if (attempt > 0) [self addLog:[NSString stringWithFormat:@"Batería: reintento %ld", (long)attempt]];
    [self refreshBattery];
    if (attempt < (NSInteger)delays.count) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[attempt].doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self ensureBatteryAttempt:attempt + 1];
        });
    } else if (self.battery < 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.state == QCStateConnected && self.battery < 0) [self addLog:@"Batería: los lentes no respondieron"];
        });
    }
}

- (void)appBecameActive {
    if (self.state != QCStateConnected) return;
    if (self.battery < 0) [self ensureBatteryAttempt:0];
    else [self refreshBattery];
}

+ (NSInteger)aiPhotoQuality {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kAIPhotoQualityKey];
    NSInteger q = v ? [v integerValue] : -1;
    // "Detallada" es para Wi-Fi. Probado: ahora con 5 llegan ~100 KB (20 s) y con 4, 640×480 de
    // 65 KB (12 s). Se usa 3 ("Fina") como punto de partida rápido.
    if (q == 5) return 3;
    return (q >= 0 && q <= 4) ? q : -1;
}

+ (void)setAiPhotoQuality:(NSInteger)quality {
    [[NSUserDefaults standardUserDefaults] setInteger:quality forKey:kAIPhotoQualityKey];
}

/// Escribe un comando `bc <comando> <largo> <CRC> <datos>` en el canal de comandos de los lentes
/// (DE5BF72A, el mismo servicio por donde responden y llega la voz).
- (BOOL)sendCommand:(uint8_t)command payload:(NSData *)payload {
    CBPeripheral *peripheral = [QCCentralManager shared].connectedPeripheral;
    CBUUID *uuid = [CBUUID UUIDWithString:@"DE5BF72A-D711-4E47-AF26-65E3012A5DC7"];
    CBCharacteristic *target = nil;
    for (CBService *service in peripheral.services) {
        for (CBCharacteristic *c in service.characteristics) if ([c.UUID isEqual:uuid]) target = c;
    }
    if (!target || peripheral.state != CBPeripheralStateConnected) return NO;
    uint16_t crc = GlassesCRC16(payload.bytes, payload.length);
    uint8_t header[6] = { 0xBC, command, (uint8_t)(payload.length & 0xFF), (uint8_t)(payload.length >> 8),
                          (uint8_t)(crc & 0xFF), (uint8_t)(crc >> 8) };
    NSMutableData *frame = [NSMutableData dataWithBytes:header length:6];
    [frame appendData:payload];
    CBCharacteristicWriteType type = (target.properties & CBCharacteristicPropertyWriteWithoutResponse)
        ? CBCharacteristicWriteWithoutResponse : CBCharacteristicWriteWithResponse;
    [peripheral writeValue:frame forCharacteristic:target type:type];
    return YES;
}

- (void)sdkTakeAIPhoto {
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeAIPhoto success:^{} fail:^(NSInteger mode) {
        NSLog(@"[GlassesHub] AI photo fail, mode %ld", (long)mode);
    }];
}

- (void)takeAIPhoto {
    [self takeAIPhotoWithQuality:[GlassesHub aiPhotoQuality]];
}

- (BOOL)sendAIPhotoQualityOnly:(NSInteger)quality {
    if (self.state != QCStateConnected) {
        [self addLog:@"Prueba de calidad: los lentes no están conectados"];
        return NO;
    }
    uint8_t q = (uint8_t)MAX(0, MIN(255, quality));
    uint8_t mode[5] = { 0x02, 0x01, 0x06, q, q };
    BOOL sent = [self sendCommand:0x41 payload:[NSData dataWithBytes:mode length:5]];
    [self addLog:sent ? [NSString stringWithFormat:@"Prueba: calidad %d enviada sola (sin disparo). Ahora haz la doble pulsación y mira la resolución", q]
                      : @"Prueba de calidad: no encontré el canal de comandos"];
    return sent;
}

/// ¿Hay una foto de ajuste en camino? (no se le pregunta a la IA)
- (BOOL)silentPhotoActive {
    if (self.calibrating) return YES;
    return self.silentPhotoRequestedAt && [[NSDate date] timeIntervalSinceDate:self.silentPhotoRequestedAt] < 45;
}

#pragma mark - Calibración de la foto

- (void)runPhotoCalibration:(void (^)(NSString *))completion {
    if (self.state != QCStateConnected) { completion(@"Los lentes no están conectados."); return; }
    if (self.calibrating) { completion(@"Ya hay una calibración en curso."); return; }
    if ([ClaudeBridge shared].busy) [[ClaudeBridge shared] stop];
    // Hipótesis: el primer número es el tamaño y el segundo la compresión (la app oficial manda los
    // dos iguales). Se prueban tamaños grandes con más compresión para que pesen menos.
    NSMutableArray *combos = [@[ @[@4, @0], @[@4, @2], @[@5, @0], @[@5, @2], @[@3, @0], @[@4, @4] ] mutableCopy];
    NSInteger q = [GlassesHub aiPhotoQuality];
    if (q < 0) q = 2;
    [combos addObject:@[@(q), @(q)]];  // al final, la elegida: la recuerdan los lentes para el gesto
    self.calibrationQueue = combos;
    self.calibrationResults = [NSMutableArray array];
    self.calibrationCompletion = completion;
    self.calibrating = YES;
    [self addLog:[NSString stringWithFormat:@"Calibración de la foto: %lu fotos de ajuste (no se le preguntan a la IA)", (unsigned long)combos.count]];
    [self calibrationNext];
}

- (void)calibrationNext {
    if (!self.calibrating) return;
    if (self.calibrationQueue.count == 0 || self.state != QCStateConnected) {
        self.calibrating = NO;
        self.calibrationCurrent = nil;
        self.lastSilentPhotoAt = [NSDate date];
        NSString *summary = self.calibrationResults.count ? [self.calibrationResults componentsJoinedByString:@"\n"] : @"Sin resultados.";
        if (self.state != QCStateConnected) summary = [summary stringByAppendingString:@"\n(Se cortó: los lentes se desconectaron.)"];
        [self addLog:[@"Calibración terminada:\n" stringByAppendingString:summary]];
        void (^done)(NSString *) = self.calibrationCompletion;
        self.calibrationCompletion = nil;
        if (done) done(summary);
        return;
    }
    NSArray<NSNumber *> *combo = self.calibrationQueue.firstObject;
    [self.calibrationQueue removeObjectAtIndex:0];
    self.calibrationCurrent = combo;
    NSUInteger step = ++self.calibrationStep;
    self.calibrationStepAt = [NSDate date];
    uint8_t a = combo[0].unsignedCharValue, b = combo[1].unsignedCharValue;
    uint8_t mode[5] = { 0x02, 0x01, 0x06, a, b };
    [self addLog:[NSString stringWithFormat:@"Calibración: probando %d,%d", a, b]];
    if (![self sendCommand:0x41 payload:[NSData dataWithBytes:mode length:5]]) {
        [self calibrationStepDone:@"no encontré el canal de comandos"];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        uint8_t shutter[3] = { 0x02, 0x01, 0x01 };
        [self sendCommand:0x41 payload:[NSData dataWithBytes:shutter length:3]];
    });
    // Si no llega en 25 s, pasar a la siguiente.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.calibrating && self.calibrationStep == step) [self calibrationStepDone:@"no llegó en 25 s"];
    });
}

/// Anota el resultado de la combinación en curso y sigue con la próxima (con una pausa).
- (void)calibrationStepDone:(NSString *)result {
    if (!self.calibrating || !self.calibrationCurrent) return;
    NSArray<NSNumber *> *combo = self.calibrationCurrent;
    self.calibrationCurrent = nil;
    NSString *line = [NSString stringWithFormat:@"%@,%@ → %@", combo[0], combo[1], result];
    [self.calibrationResults addObject:line];
    [self addLog:[@"Calibración: " stringByAppendingString:line]];
    self.calibrationRetries = 0;
    // Después de cada foto los lentes quedan unos segundos en modo voz y rechazan la siguiente.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self calibrationNext];
    });
}

- (BOOL)restoreFastPhotos {
    if (self.state != QCStateConnected) return NO;
    self.silentPhotoRequestedAt = [NSDate date];
    NSInteger q = [GlassesHub aiPhotoQuality];
    if (q < 0) q = 3;
    [self addLog:[NSString stringWithFormat:@"Restablecer fotos rápidas: foto de ajuste con calidad %ld (no se le pregunta a la IA)", (long)q]];
    [self takeAIPhotoWithQuality:q];
    return YES;
}

- (void)takeAIPhotoWithQuality:(NSInteger)quality {
    if (self.state != QCStateConnected) return;
    if (quality < 0) { [self sdkTakeAIPhoto]; return; }
    quality = MIN(255, quality);
    // Secuencia de la app oficial: modo foto de IA con la calidad (02 01 06 q q) y luego el disparo (02 01 01).
    uint8_t mode[5] = { 0x02, 0x01, 0x06, (uint8_t)quality, (uint8_t)quality };
    if (![self sendCommand:0x41 payload:[NSData dataWithBytes:mode length:5]]) {
        [self addLog:@"No encontré el canal de comandos: foto de IA como antes"];
        [self sdkTakeAIPhoto];
        return;
    }
    NSDate *requested = [NSDate date];
    self.aiPhotoRequestedAt = requested;
    [self addLog:[NSString stringWithFormat:@"Foto de IA pedida con calidad %ld (comando directo)", (long)quality]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        uint8_t shutter[3] = { 0x02, 0x01, 0x01 };
        [self sendCommand:0x41 payload:[NSData dataWithBytes:shutter length:3]];
    });
    // Si los lentes no avisan "foto lista", usar el método de siempre.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.aiPhotoRequestedAt != requested || self.calibrating) return;
        BOOL ready = self.lastPhotoReady && [self.lastPhotoReady timeIntervalSinceDate:requested] > 0;
        if (ready) return;
        [self addLog:@"Los lentes no respondieron a la foto con calidad: se pide como antes"];
        [self sdkTakeAIPhoto];
    });
}

- (void)takePhoto {
    [self takePhotoWithCompletion:^(BOOL ok, NSInteger mode) {}];
}

- (void)takePhotoWithCompletion:(void (^)(BOOL, NSInteger))completion {
    if (self.state != QCStateConnected) { completion(NO, -1); return; }
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModePhoto success:^{
        dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, 0); });
    } fail:^(NSInteger mode) {
        [self addLog:[NSString stringWithFormat:@"No se pudo tomar la foto (modo %ld: los lentes estaban ocupados)", (long)mode]];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, mode); });
    }];
}

- (BOOL)photoInTransit {
    if (!self.lastPhotoReady) return NO;
    NSTimeInterval sinceReady = [[NSDate date] timeIntervalSinceDate:self.lastPhotoReady];
    if (sinceReady > 40) return NO;
    if (self.lastImageAt && [self.lastImageAt timeIntervalSinceDate:self.lastPhotoReady] > -0.5) return NO;  // ya llegó
    if (self.photoChunks == 0) return sinceReady < 10;                       // avisada, todavía no empieza
    return [self secondsSinceLastPhotoChunk] < 4;                            // llegando
}

- (void)startVideo {
    if (self.state != QCStateConnected) return;
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeVideo success:^{
        self.recordingVideo = YES;
        [self notify];
    } fail:^(NSInteger mode) {
        [self addLog:[NSString stringWithFormat:@"No se pudo grabar video (modo %ld)", (long)mode]];
    }];
}

- (void)stopVideo {
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeVideoStop success:^{
        self.recordingVideo = NO;
        [self notify];
    } fail:^(NSInteger mode) {
        self.recordingVideo = NO;
        [self notify];
    }];
}

- (void)openWiFiTransfer:(void (^)(NSString *, NSString *, NSString *))completion {
    [self openWiFiTransferAttempt:0 completion:completion];
}

/// Los lentes rechazan el Wi-Fi si están ocupados (guardando una foto, mandando una foto de IA):
/// se reintenta hasta 4 veces, cada 2 s, antes de rendirse.
- (void)openWiFiTransferAttempt:(NSInteger)attempt completion:(void (^)(NSString *, NSString *, NSString *))completion {
    if (self.state != QCStateConnected) {
        completion(nil, nil, @"Los lentes no están conectados por Bluetooth.");
        return;
    }
    [QCSDKCmdCreator openWifiWithMode:QCOperatorDeviceModeTransfer success:^(NSString *ssid, NSString *password) {
        [self addLog:[NSString stringWithFormat:@"Wi-Fi de los lentes activo: %@%@", ssid ?: @"?",
                      attempt ? [NSString stringWithFormat:@" (intento %ld)", (long)attempt + 1] : @""]];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ssid, password, nil); });
    } fail:^(NSInteger mode) {
        [self addLog:[NSString stringWithFormat:@"No se pudo activar el Wi-Fi (modo %ld, intento %ld)", (long)mode, (long)attempt + 1]];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (mode == QCOperatorDeviceModeVideo) {
                completion(nil, nil, @"Los lentes están grabando video. Detén la grabación e intenta de nuevo.");
            } else if (attempt < 3) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self openWiFiTransferAttempt:attempt + 1 completion:completion];
                });
            } else {
                completion(nil, nil, @"Los lentes no pudieron activar su Wi-Fi. Intenta de nuevo en unos segundos.");
            }
        });
    }];
}

- (void)fetchGlassesIP:(void (^)(NSString *))completion {
    [QCSDKCmdCreator getDeviceWifiIPSuccess:^(NSString *ip) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ip.length ? ip : nil); });
    } failed:^{
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
    }];
}

- (void)stopWiFiTransfer {
    if (self.state != QCStateConnected) return;
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeTransferStop success:^{
        [self addLog:@"Wi-Fi de los lentes apagado"];
    } fail:^(NSInteger mode) {
        [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModePhoto success:^{} fail:^(NSInteger m) {}];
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
    // Se alejaron o se apagaron: guardar dónde quedaron (no cuando se desvinculan a propósito).
    if (self.state == QCStateConnected && state != QCStateConnected && state != QCStateUnbind) {
        [[GlassesLocator shared] glassesDisconnected];
    }
    if (state != self.state) {
        NSString *name = @{ @(QCStateUnbind): @"sin vincular", @(QCStateConnecting): @"conectando…",
                            @(QCStateConnected): @"conectados", @(QCStateDisconnecting): @"desconectando…",
                            @(QCStateDisconnected): @"desconectados" }[@(state)] ?: [NSString stringWithFormat:@"estado %ld", (long)state];
        BOOL background = [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
        [self addLog:[NSString stringWithFormat:@"Lentes %@ (Bluetooth)%@", name, background ? @" — app en segundo plano" : @""]];
    }
    self.state = state;
    self.deviceName = [QCCentralManager shared].connectedPeripheral.name;
    if (state != QCStateConnected) self.battery = -1;
    [self notify];
    if (becameConnected || (state == QCStateConnected && self.battery < 0)) {
        // Pequeña espera para que el SDK termine de preparar la conexión.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [QCSDKCmdCreator setupDeviceDateTime:^(BOOL ok, NSError *err) {}];
            [self ensureBatteryAttempt:0];
        });
    }
}

#pragma mark - QCSDKManagerDelegate

- (void)didUpdateMediaWithPhotoCount:(NSInteger)photo videoCount:(NSInteger)video audioCount:(NSInteger)audio type:(NSInteger)type {
    BOOL newRecording = audio > self.audioCount && audio > 0;
    self.photoCount = photo;
    self.videoCount = video;
    self.audioCount = audio;
    [self notify];
    [self addLog:[NSString stringWithFormat:@"Media: tipo %ld (fotos %ld, videos %ld, audios %ld)", (long)type, (long)photo, (long)video, (long)audio]];
    if (newRecording) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:GlassesHubNewRecordingNotification object:self];
        });
    }
}

- (void)didUpdateBatteryLevel:(NSInteger)battery charging:(BOOL)charging {
    self.battery = battery;
    self.charging = charging;
    [self notify];
}

- (void)didReceiveAIChatImageData:(NSData *)imageData {
    NSLog(@"[GlassesHub] foto de IA recibida (%lu bytes)", (unsigned long)imageData.length);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSData *jpeg = [self jpegFrom:imageData];
        // Solo se anota si parece cortada: se manda igual (Claude avisa si la ve dañada).
        BOOL complete = [self isCompleteJPEG:jpeg];
        self.lastImageAt = [NSDate date];
        UIImage *image = [UIImage imageWithData:jpeg];
        NSString *size = image ? [NSString stringWithFormat:@"%.0f×%.0f; ", image.size.width * image.scale, image.size.height * image.scale] : @"";
        BOOL silent = [self silentPhotoActive];
        [self addLog:[NSString stringWithFormat:@"%@ (%@%lu bytes; %@)%@", silent ? @"Foto de ajuste recibida" : @"Foto de IA recibida", size,
                      (unsigned long)jpeg.length, [self transferSummary], complete ? @"" : @" POSIBLEMENTE INCOMPLETA"]];
        if (self.calibrating) {
            NSTimeInterval took = self.calibrationStepAt ? [[NSDate date] timeIntervalSinceDate:self.calibrationStepAt] : 0;
            [self calibrationStepDone:[NSString stringWithFormat:@"%@%.0f KB en %.1f s%@", size, jpeg.length / 1024.0, took,
                                       complete ? @"" : @" (incompleta)"]];
            [self notify];
            return;
        }
        if (silent) {
            self.silentPhotoRequestedAt = nil;
            self.lastSilentPhotoAt = [NSDate date];
            [self addLog:@"Listo: haz la doble pulsación y revisa que la foto llegue en unos 5 s"];
            [self notify];
            return;
        }
        [[ClaudeBridge shared] handleGlassesImage:jpeg];
        [self notify];
    });
}

@end
