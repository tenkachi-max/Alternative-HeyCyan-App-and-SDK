//
//  ClaudeBridge.m
//  QCSDKDemo
//

#import "ClaudeBridge.h"
#import "ClaudeTools.h"
#import "ClaudeStream.h"
#import "GlassesVoiceStream.h"
#import "ClaudeMemory.h"
#import "VoiceCorrections.h"
#import "LensSpeechPlayer.h"
#import "GlassesHub.h"
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#import <Security/Security.h>

NSString * const ClaudeBridgeStatusNotification  = @"ClaudeBridgeStatusNotification";
NSString * const ClaudeBridgeEntriesNotification = @"ClaudeBridgeEntriesNotification";

static NSString * const kKeychainService   = @"lentes.claude.bridge";
static NSString * const kKeychainAccount   = @"anthropic-api-key";
static NSString * const kModelDefaultsKey  = @"ClaudeBridgeModel";
static NSString * const kFollowUpKey       = @"ClaudeBridgeContinueListening";
static NSString * const kVoiceKey          = @"ClaudeBridgeVoiceIdentifier";
static NSString * const kPhoneMicKey       = @"ClaudeBridgeUsePhoneMic";
static NSString * const kStreamingKey      = @"ClaudeBridgeStreaming";
static NSString * const kMicSourceKey      = @"ClaudeBridgeMicSource";
static NSString * const kBeepCueKey        = @"ClaudeBridgeBeepCue";
static NSString * const kServerASRKey      = @"ClaudeBridgeServerRecognition";
static NSString * const kPauseLevelKey     = @"ClaudeBridgePauseLevel";
static NSString * const kDefaultModel      = @"claude-sonnet-5-5";
static NSString * const kAPIURL            = @"https://api.anthropic.com/v1/messages";

static const NSTimeInterval kNoSpeechTimeout  = 6.0;   // primera pregunta: si no dices nada
static const NSTimeInterval kFollowUpTimeout  = 4.5;   // seguir conversando: espera más corta
static const NSTimeInterval kSilenceAfterTalk = 1.9;   // pausa que cierra la pregunta (frases cortas; ajuste "Normal")
static const NSTimeInterval kSilenceAfterLong = 1.5;   // pausa que cierra la pregunta (4 palabras o más; ajuste "Normal")
static const NSTimeInterval kMaxListen        = 30.0;  // tope de grabación
static const NSUInteger     kMaxHistory       = 12;    // mensajes de texto recordados
static const NSUInteger     kMaxEntries       = 60;    // capturas guardadas en el historial
static const NSInteger      kMaxRounds        = 8;     // vueltas de herramientas por pregunta

@interface ClaudeBridge () <AVSpeechSynthesizerDelegate>
@property (nonatomic, strong) AVSpeechSynthesizer *synth;
@property (nonatomic, strong) AVAudioEngine *engine;
@property (nonatomic, strong) SFSpeechRecognizer *recognizer;
@property (nonatomic, strong) SFSpeechAudioBufferRecognitionRequest *request;
@property (nonatomic, strong) SFSpeechRecognitionTask *task;
@property (nonatomic, strong) NSData *pendingImage;
@property (nonatomic, strong) NSData *queuedImage;   // foto que llegó mientras pensaba
@property (nonatomic, assign) BOOL expectingImage;   // los lentes avisaron que viene una foto
@property (nonatomic, assign) BOOL waitingForImage;  // ya terminaste de hablar y falta la foto
@property (nonatomic, copy) NSString *waitingQuestion;
@property (nonatomic, strong) NSTimer *waitTimer;
@property (nonatomic, strong) NSDate *lastImageAt;
@property (nonatomic, assign) BOOL silentAnswer;     // pregunta escrita: no leer la respuesta en voz alta
@property (nonatomic, copy) NSString *transcript;
@property (nonatomic, strong) NSTimer *silenceTimer;
@property (nonatomic, strong) NSTimer *maxTimer;
@property (nonatomic, assign) BOOL listening;
@property (nonatomic, assign) BOOL isFollowUp;
@property (nonatomic, assign) BOOL listenAfterSpeech;
@property (nonatomic, assign) BOOL followUpAfterSpeech;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *history;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *mutableEntries;
@property (nonatomic, strong) NSMutableArray<NSString *> *actionsThisTurn;
@property (nonatomic, assign, readwrite) BOOL busy;
@property (nonatomic, copy, readwrite) NSString *lastStatus;
@property (nonatomic, assign) UIBackgroundTaskIdentifier bgTask;
@property (nonatomic, assign) NSUInteger speechToken;      // cambia cada vez que se habla o se corta la voz
@property (nonatomic, strong) AVSpeechUtterance *currentUtterance;
@property (nonatomic, strong) NSTimer *speechWatchdog;
@property (nonatomic, assign) BOOL talking;               // hablando (voz optimizada o normal)
@property (nonatomic, assign) NSUInteger requestToken;     // invalida respuestas de preguntas canceladas
@property (nonatomic, assign) BOOL thinking;               // esperando a la API o ejecutando herramientas
@property (nonatomic, assign) NSInteger listenRestarts;
// Streaming: la respuesta se dice por frases mientras llega.
@property (nonatomic, strong) ClaudeStream *activeStream;
@property (nonatomic, assign) BOOL streamingBroken;        // falló en esta sesión de la app: usar el modo normal
@property (nonatomic, copy) NSString *currentQuestion;  // pregunta en curso (para guardarla si se corta)
@property (nonatomic, strong) NSData *currentImage;
@property (nonatomic, strong) NSMutableString *answerText;      // todo el texto de la respuesta (todas las vueltas)
@property (nonatomic, strong) NSMutableString *pendingSpeech;   // texto que todavía no forma una frase completa
@property (nonatomic, assign) BOOL streamingSpeech;        // se está diciendo la respuesta por frases
@property (nonatomic, assign) BOOL streamSpeechClosed;     // ya no vendrán más frases
@property (nonatomic, assign) BOOL streamPlainVoice;       // las frases van por la voz normal
@property (nonatomic, assign) BOOL streamPlainStarted;
@property (nonatomic, assign) BOOL streamMuted;            // la voz normal no arrancó: no decir más
@property (nonatomic, assign) NSTimeInterval streamLeadIn;
@property (nonatomic, assign) NSUInteger streamSentences;
@property (nonatomic, strong) NSMutableArray<AVSpeechUtterance *> *plainQueue;
@property (nonatomic, strong) NSDate *questionSentAt;
@property (nonatomic, copy) NSString *lastLoggedRoute;
@property (nonatomic, assign) BOOL listeningByData;   // escuchando la voz de los lentes como datos
@property (nonatomic, assign) BOOL dataMicFailed;     // falló en esta pregunta: usar el micrófono
@property (nonatomic, assign) BOOL waitingPhotoToListen;  // foto en camino: se escucha cuando llegue
@property (nonatomic, strong) NSTimer *photoWaitTimer;
@property (nonatomic, strong) NSDate *photoWaitStarted;
// Bip para avisar que ya escucha.
@property (nonatomic, strong) AVAudioEngine *cueEngine;
@property (nonatomic, strong) AVAudioPlayerNode *cueNode;
@property (nonatomic, copy) void (^cueCompletion)(BOOL played);  // aviso pendiente del bip en curso
@property (nonatomic, assign) BOOL endingConversation;   // sonando el aviso de "conversación terminada"
// Cambia cada vez que empieza o termina una conversación: invalida los pasos retrasados
// (escuchar de nuevo, reintentar el micrófono, permisos) que quedaron de la anterior.
@property (nonatomic, assign) NSUInteger flowToken;
// Rendimiento: tiempos por etapa y compatibilidad con la API.
@property (nonatomic, strong) NSDate *listenStartedAt;
/// Cuándo se tocó "Preguntar" en la app (para no confundir un botón automático de los lentes).
@property (nonatomic, strong) NSDate *appAskAt;
@property (nonatomic, assign) NSTimeInterval listenDuration;
@property (nonatomic, strong) NSDate *firstTextAt;
@property (nonatomic, strong) NSDate *firstSentenceAt;
@property (nonatomic, copy) NSString *currentEffort;
@property (nonatomic, copy) NSString *currentSentText;   // el texto tal como se envió (para la caché)
@property (nonatomic, assign) BOOL noEffort;             // la API no aceptó output_config.effort
@property (nonatomic, assign) BOOL noHistoryCache;       // la API no aceptó cache_control en mensajes
@property (nonatomic, assign) BOOL legacyWebSearch;      // la API no aceptó web_search_20260209
// El system y las herramientas quedan fijos durante una pregunta (todas sus vueltas): si cambian a
// mitad (p. ej. la memoria después de guardar_memoria), la API rechaza el razonamiento ya hecho (400).
@property (nonatomic, copy) NSArray *questionSystem;
// Detección de voz por el volumen del audio: mientras sigas hablando, la pausa no cierra la pregunta
// (antes se medía solo desde el último texto entendido y cortaba en las pausas para pensar).
@property (atomic, assign) double lastVoiceAt;         // CFAbsoluteTime de la última vez que hubo voz
@property (atomic, assign) double noiseFloor;          // ruido de fondo medido (se adapta)
@property (nonatomic, assign) NSTimeInterval silenceInterval;  // pausa que se está esperando
@property (nonatomic, assign) NSUInteger voiceExtensions;      // veces que se alargó la escucha
@property (nonatomic, assign) double silenceStartedAt;         // desde cuándo se espera la pausa (último texto)
@property (atomic, assign) double lastLevel;                   // volumen del último trozo (para el registro)
@property (nonatomic, copy) NSArray *questionTools;
@property (nonatomic, strong) NSDate *lastApiCallAt;     // para saber si conviene precalentar
@property (nonatomic, assign) NSTimeInterval lastSilence;  // pausa usada para cerrar la última pregunta
// Reconocimiento de voz: último resultado (con sus lecturas alternativas) y fallas del modo en línea.
@property (nonatomic, strong) SFSpeechRecognitionResult *lastRecognition;
@property (atomic, assign) BOOL usingModern;                    // la escucha en curso usa el motor nuevo (iOS 26)
@property (nonatomic, strong) NSDate *modernFailedAt;           // si falla, 5 min con el de siempre
@property (nonatomic, assign) BOOL recognitionOnServer;        // la escucha en curso usa el servidor de Apple
@property (nonatomic, strong) NSDate *serverRecognitionFailedAt;
@property (nonatomic, copy) NSString *pendingAlternatives;   // otras lecturas, para la próxima pregunta
@end

@implementation ClaudeBridge

+ (instancetype)shared {
    static ClaudeBridge *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[ClaudeBridge alloc] init]; });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _synth = [[AVSpeechSynthesizer alloc] init];
        _synth.delegate = self;
        _engine = [[AVAudioEngine alloc] init];
        _recognizer = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:@"es-CL"]];
        if (!_recognizer) {
            _recognizer = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:@"es-ES"]];
        }
        _history = [NSMutableArray array];
        _actionsThisTurn = [NSMutableArray array];
        _transcript = @"";
        _lastStatus = @"";
        _bgTask = UIBackgroundTaskInvalid;
        _mutableEntries = [NSMutableArray array];
        _answerText = [NSMutableString string];
        _pendingSpeech = [NSMutableString string];
        _plainQueue = [NSMutableArray array];
        [LensSpeechPlayer shared].logHandler = ^(NSString *line) {
            [[GlassesHub shared] logEvent:[@"Voz: " stringByAppendingString:line]];
        };
        [self loadEntries];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(audioInterrupted:) name:AVAudioSessionInterruptionNotification object:nil];
        [nc addObserver:self selector:@selector(inputEngineChanged:) name:AVAudioEngineConfigurationChangeNotification object:nil];
        [nc addObserver:self selector:@selector(audioRouteChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
    }
    return self;
}

#pragma mark - Ajustes

+ (NSDictionary *)keychainQuery {
    return @{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
              (__bridge id)kSecAttrService: kKeychainService,
              (__bridge id)kSecAttrAccount: kKeychainAccount };
}

+ (NSString *)apiKey {
    NSMutableDictionary *q = [[self keychainQuery] mutableCopy];
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &result);
    if (st != errSecSuccess || result == NULL) return nil;
    NSData *data = (__bridge_transfer NSData *)result;
    NSString *key = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return key.length ? key : nil;
}

+ (void)setApiKey:(NSString *)key {
    SecItemDelete((__bridge CFDictionaryRef)[self keychainQuery]);
    NSString *clean = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length == 0) return;
    NSMutableDictionary *add = [[self keychainQuery] mutableCopy];
    add[(__bridge id)kSecValueData] = [clean dataUsingEncoding:NSUTF8StringEncoding];
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    SecItemAdd((__bridge CFDictionaryRef)add, NULL);
}

+ (NSString *)model {
    NSString *m = [[NSUserDefaults standardUserDefaults] stringForKey:kModelDefaultsKey];
    return m.length ? m : kDefaultModel;
}

+ (void)setModel:(NSString *)model {
    NSString *clean = [model stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length) [[NSUserDefaults standardUserDefaults] setObject:clean forKey:kModelDefaultsKey];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:kModelDefaultsKey];
}

+ (BOOL)continueListening {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kFollowUpKey];
    return v ? [v boolValue] : YES;
}

+ (void)setContinueListening:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kFollowUpKey];
}

+ (BOOL)beepCue {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kBeepCueKey];
    return v ? [v boolValue] : YES;
}

+ (void)setBeepCue:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:kBeepCueKey]; }

+ (BOOL)serverRecognition {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kServerASRKey];
    return v ? [v boolValue] : YES;
}

+ (NSInteger)pauseLevel {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kPauseLevelKey];
    return v ? MAX(0, MIN(2, [v integerValue])) : 1;
}

+ (void)setPauseLevel:(NSInteger)level {
    [[NSUserDefaults standardUserDefaults] setInteger:MAX(0, MIN(2, level)) forKey:kPauseLevelKey];
}

/// Pausa que da por terminada la pregunta, según el ajuste (Corta / Normal / Larga) y lo dicho.
- (NSTimeInterval)pauseAfterWords:(NSUInteger)words {
    NSTimeInterval base = words >= 4 ? kSilenceAfterLong : kSilenceAfterTalk;
    NSInteger level = [ClaudeBridge pauseLevel];
    if (level == 0) base -= 0.3;
    else if (level == 2) base += 0.8;
    // El motor nuevo entrega el texto más tarde: un poco más de margen.
    if (self.usingModern) base += 0.4;
    return base;
}

+ (void)setServerRecognition:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kServerASRKey];
    if (on) [ClaudeBridge shared].serverRecognitionFailedAt = nil;
}

+ (BOOL)modernRecognition {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"voz.motorNuevo"];
}

+ (void)setModernRecognition:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"voz.motorNuevo"];
    if (on) [ClaudeBridge shared].modernFailedAt = nil;
}

+ (BOOL)streamingEnabled {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kStreamingKey];
    return v ? [v boolValue] : YES;
}

+ (void)setStreamingEnabled:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kStreamingKey];
    if (on) [ClaudeBridge shared].streamingBroken = NO;  // volver a intentarlo
}

+ (ClaudeMicSource)micSource {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    id v = [d objectForKey:kMicSourceKey];
    if (v) {
        NSInteger n = [v integerValue];
        if (n >= ClaudeMicSourceGlassesCall && n <= ClaudeMicSourceGlassesData) return (ClaudeMicSource)n;
    }
    if ([d objectForKey:kPhoneMicKey]) {  // ajuste antiguo
        return [d boolForKey:kPhoneMicKey] ? ClaudeMicSourcePhone : ClaudeMicSourceGlassesCall;
    }
    // Instalación nueva: la voz por datos (funciona con la app cerrada y no hace lentas las fotos).
    return ClaudeMicSourceGlassesData;
}

+ (void)setMicSource:(ClaudeMicSource)source {
    [[NSUserDefaults standardUserDefaults] setInteger:source forKey:kMicSourceKey];
}

+ (NSString *)micSourceName {
    switch ([self micSource]) {
        case ClaudeMicSourcePhone: return @"micrófono del iPhone";
        case ClaudeMicSourceGlassesData: return @"voz de los lentes por datos";
        default: return @"micrófono de los lentes";
    }
}

+ (BOOL)useiPhoneMic { return [self micSource] == ClaudeMicSourcePhone; }
+ (void)setUseiPhoneMic:(BOOL)on { [self setMicSource:on ? ClaudeMicSourcePhone : ClaudeMicSourceGlassesCall]; }

/// Sin cambio de perfil Bluetooth (los lentes no pasan a modo llamada): pausas más cortas.
+ (BOOL)noProfileSwitch { return [self micSource] != ClaudeMicSourceGlassesCall; }

/// Escuchar la voz de los lentes como datos en esta pregunta.
- (BOOL)listenByData {
    return [ClaudeBridge micSource] == ClaudeMicSourceGlassesData && !self.dataMicFailed;
}

- (void)log:(NSString *)line {
    NSLog(@"[ClaudeBridge] %@", line);
    [[GlassesHub shared] logEvent:[@"IA: " stringByAppendingString:line]];
}

- (void)resetConversation {
    [self.history removeAllObjects];
    [self setStatus:@"Conversación nueva"];
}

#pragma mark - Historial guardado

- (NSURL *)documentsURL {
    return [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
}

- (NSURL *)entriesFileURL { return [[self documentsURL] URLByAppendingPathComponent:@"claude_historial.json"]; }

- (NSURL *)capturesDirURL {
    NSURL *dir = [[self documentsURL] URLByAppendingPathComponent:@"capturas" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (NSArray<NSDictionary *> *)entries { return [self.mutableEntries copy]; }

- (void)loadEntries {
    NSData *data = [NSData dataWithContentsOfURL:[self entriesFileURL]];
    if (!data) return;
    NSArray *raw = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![raw isKindOfClass:[NSArray class]]) return;
    for (NSDictionary *d in raw) {
        if (![d isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *e = [d mutableCopy];
        e[@"fecha"] = [NSDate dateWithTimeIntervalSince1970:[d[@"fecha"] doubleValue]];
        [self.mutableEntries addObject:e];
    }
}

- (void)saveEntries {
    NSMutableArray *raw = [NSMutableArray array];
    for (NSDictionary *e in self.mutableEntries) {
        NSMutableDictionary *d = [e mutableCopy];
        d[@"fecha"] = @([(NSDate *)e[@"fecha"] timeIntervalSince1970]);
        [raw addObject:d];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil];
    [data writeToURL:[self entriesFileURL] atomically:YES];
}

- (void)addEntryQuestion:(NSString *)question answer:(NSString *)answer image:(NSData *)image actions:(NSArray *)actions {
    NSMutableDictionary *e = [@{ @"id": [NSUUID UUID].UUIDString,
                                 @"fecha": [NSDate date],
                                 @"pregunta": question ?: @"",
                                 @"respuesta": answer ?: @"",
                                 @"acciones": [actions componentsJoinedByString:@" · "] ?: @"" } mutableCopy];
    if (image) {
        NSString *name = [NSString stringWithFormat:@"%@.jpg", [NSUUID UUID].UUIDString];
        if ([image writeToURL:[[self capturesDirURL] URLByAppendingPathComponent:name] atomically:YES]) {
            e[@"imagen"] = name;
            UIImage *img = [UIImage imageWithData:image];
            if (img) e[@"resolucion"] = [NSString stringWithFormat:@"%.0f×%.0f", img.size.width * img.scale, img.size.height * img.scale];
        }
    }
    [self.mutableEntries insertObject:e atIndex:0];
    while (self.mutableEntries.count > kMaxEntries) {
        NSDictionary *old = self.mutableEntries.lastObject;
        if (old[@"imagen"]) {
            [[NSFileManager defaultManager] removeItemAtURL:[[self capturesDirURL] URLByAppendingPathComponent:old[@"imagen"]] error:nil];
        }
        [self.mutableEntries removeLastObject];
    }
    [self saveEntries];
    [[NSNotificationCenter defaultCenter] postNotificationName:ClaudeBridgeEntriesNotification object:self];
}

- (UIImage *)imageForEntry:(NSDictionary *)entry {
    NSString *name = entry[@"imagen"];
    if (![name isKindOfClass:[NSString class]]) return nil;
    return [UIImage imageWithContentsOfFile:[[self capturesDirURL] URLByAppendingPathComponent:name].path];
}

- (BOOL)updateQuestion:(NSString *)question forEntryDated:(NSDate *)date {
    for (NSUInteger i = 0; i < self.mutableEntries.count; i++) {
        NSDate *d = self.mutableEntries[i][@"fecha"];
        if ([d isKindOfClass:[NSDate class]] && fabs([d timeIntervalSinceDate:date]) < 0.001) {
            NSMutableDictionary *e = [self.mutableEntries[i] mutableCopy];
            if (!e[@"pregunta_original"]) e[@"pregunta_original"] = e[@"pregunta"] ?: @"";
            e[@"pregunta"] = question;
            self.mutableEntries[i] = e;
            [self saveEntries];
            [[NSNotificationCenter defaultCenter] postNotificationName:ClaudeBridgeEntriesNotification object:self];
            return YES;
        }
    }
    return NO;
}

- (void)clearEntries {
    [[NSFileManager defaultManager] removeItemAtURL:[self capturesDirURL] error:nil];
    [self.mutableEntries removeAllObjects];
    [self saveEntries];
    [[NSNotificationCenter defaultCenter] postNotificationName:ClaudeBridgeEntriesNotification object:self];
}

#pragma mark - Entradas

- (void)handleGlassesImage:(NSData *)imageData {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.suspended) return;
        // La misma foto puede llegar por dos caminos del SDK: ignorar el duplicado.
        if (self.lastImageAt && [[NSDate date] timeIntervalSinceDate:self.lastImageAt] < 3.0) return;
        self.lastImageAt = [NSDate date];
        [self startQuestionWithImage:imageData];
    });
}

- (void)photoIncoming {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.suspended) return;
        self.expectingImage = YES;
        if (!self.busy) {
            [self beginQuestionWithImage:nil];
            return;
        }
        if (self.listening && self.listeningByData && self.transcript.length == 0) {
            // La voz por datos corta la transferencia de la foto: dejar de escuchar, esperar la foto
            // y volver a escuchar apenas llegue (todavía no habías dicho nada).
            [self log:@"Foto en camino mientras escuchaba por datos: se pausa la escucha"];
            [self cancelListening];
            [self waitForPhotoThenListen];
            return;
        }
        if (self.waitingPhotoToListen) {
            // Llegó otro aviso de foto (por ejemplo, el respaldo que la pide de nuevo): esperar
            // desde ahora, para no ponerse a escuchar justo cuando empieza a llegar (la cortaría).
            [self waitForPhotoThenListen];
            return;
        }
        if (self.listening || self.listenAfterSpeech || self.waitingForImage) return; // la foto se sumará sola
        if (self.talking) {
            // Estaba respondiendo: cortar y escuchar la pregunta sobre la nueva foto.
            self.followUpAfterSpeech = NO;
            [self stopTalking];
            [self beginQuestionWithImage:nil];
        }
        // Si está pensando, expectingImage queda activo y la foto se usará en la siguiente pregunta.
    });
}

/// Botón de voz de los lentes: si el asistente está activo (escuchando, pensando o hablando) lo
/// corta y termina la conversación; si está libre, empieza una conversación nueva.
- (void)askWithoutImage {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.suspended || self.endingConversation) return;
        if (self.waitingPhotoToListen) {
            // Foto del gesto en camino: la pregunta se escucha apenas llegue (no se corta).
            [self log:@"Botón de voz mientras llega la foto: se escucha apenas llegue"];
            return;
        }
        // Con la doble pulsación de captura, los lentes mandan solos un "botón de voz" justo al
        // terminar de enviar la foto: no es la persona apretando, así que no corta nada.
        if (self.lastImageAt && [[NSDate date] timeIntervalSinceDate:self.lastImageAt] < 4.0) {
            [self log:@"Botón de voz automático después de la foto: se ignora"];
            return;
        }
        // Al pasar los lentes a modo voz con una foto a medio enviar, ellos mismos mandan un "botón
        // de voz" un segundo después: cortaba la conversación sin que nadie apretara nada.
        if (self.listening && self.transcript.length == 0 && self.listenStartedAt &&
            [[NSDate date] timeIntervalSinceDate:self.listenStartedAt] < 2.5 &&
            [GlassesHub shared].photoInTransit) {
            [self log:@"Botón de voz automático al empezar a escuchar (había una foto en camino): se ignora"];
            return;
        }
        // Recién se tocó "Preguntar" en la app y todavía no se escucha nada: el aviso que mandan
        // los lentes al pasar a modo voz no debe cortar la pregunta.
        if (self.busy && self.transcript.length == 0 && self.appAskAt &&
            [[NSDate date] timeIntervalSinceDate:self.appAskAt] < 3.0) {
            [self log:@"Botón de voz justo después de Preguntar en la app: se ignora"];
            return;
        }
        if (self.busy) {
            [self endConversationFromButton];
            return;
        }
        [self startQuestionWithImage:nil];
    });
}

- (void)endConversationFromButton {
    [self log:[NSString stringWithFormat:@"Botón de voz: se corta y termina la conversación (%@)", [self activityName]]];
    [self cancelEverything];
    // La próxima vez empieza una conversación nueva (sin el contexto anterior).
    [self.history removeAllObjects];
    // Dos tonos de bajada para confirmar que se cortó.
    self.endingConversation = YES;
    [self configureAudioSessionForSpeaking];
    NSUInteger t = self.speechToken, flow = self.flowToken;
    [self playTones:@[@1320, @880] leadIn:([ClaudeBridge noProfileSwitch] ? 0.1 : 0.3) completion:^(BOOL played) {
        self.endingConversation = NO;
        if (t != self.speechToken || flow != self.flowToken) return;  // ya empezó otra cosa
        [self finishWithStatus:@"Conversación terminada"];
    }];
}

/// Qué estaba haciendo el asistente (para el registro).
- (NSString *)activityName {
    if (self.waitingPhotoToListen) return @"esperando la foto";
    if (self.listening) return self.isFollowUp ? @"escuchando \"¿algo más?\"" : @"escuchando";
    if (self.waitingForImage) return @"esperando la foto para responder";
    if (self.streamingSpeech && self.thinking) return @"respondiendo mientras llega";
    if (self.thinking) return @"pensando";
    if (self.talking) return @"hablando";
    return @"entre una respuesta y la siguiente";
}

/// Corta todo lo que esté en curso (escuchar, esperar una foto, pensar, hablar) sin terminar la
/// conversación: quien llama decide qué sigue. La respuesta en curso se descarta.
- (void)cancelEverything {
    self.flowToken++;   // pasos retrasados de lo anterior ya no corren
    if (self.listening) {
        self.transcript = @"";
        [self cancelListening];
    }
    self.pendingImage = nil;
    self.queuedImage = nil;
    self.pendingAlternatives = nil;
    self.listenAfterSpeech = NO;
    self.followUpAfterSpeech = NO;
    self.waitingForImage = NO;
    [self.waitTimer invalidate]; self.waitTimer = nil;
    [self cancelPhotoWait];
    // Primero la voz: si la respuesta todavía llegaba, stopTalking guarda lo que alcanzó a decir.
    [self stopTalking];
    if (self.thinking || self.activeStream) {
        self.requestToken++;
        [self.activeStream cancel];
        self.activeStream = nil;
        self.thinking = NO;
    }
}

- (BOOL)announce:(NSString *)text {
    if (self.busy || text.length == 0) return NO;
    self.busy = YES;
    self.endingConversation = NO;
    [self beginBackgroundTask];
    [self speak:text thenListen:NO followUp:NO];
    return YES;
}

- (void)askText:(NSString *)text image:(NSData *)image speak:(BOOL)speak {
    dispatch_async(dispatch_get_main_queue(), ^{
        // Una pregunta nueva reemplaza a la anterior (antes se rechazaba y el texto escrito se perdía).
        if (self.busy) [self log:[NSString stringWithFormat:@"Pregunta escrita: se corta lo anterior (%@)", [self activityName]]];
        [self cancelEverything];
        self.endingConversation = NO;

        self.busy = YES;
        self.silentAnswer = !speak;
        [self beginBackgroundTask];
        if ([ClaudeBridge apiKey] == nil) {
            [self failWith:@"Falta configurar la clave de la API en Ajustes."];
            return;
        }
        NSString *clean = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (clean.length == 0) clean = image ? @"¿Qué ves en esta foto?" : @"Hola";
        self.listenDuration = 0;  // pregunta escrita: no hubo escucha
        [self askClaude:clean image:image];
    });
}

/// Termina con un error: lo dice en voz alta o, si la pregunta fue escrita, lo deja como estado.
- (void)failWith:(NSString *)message {
    [self recordPartialAnswer:@"respuesta incompleta"];
    if (self.streamingSpeech && !self.silentAnswer) {
        // Ya estaba diciendo la respuesta: el aviso va al final, sin cortar lo que suena.
        [self enqueueSentence:message];
        self.followUpAfterSpeech = NO;
        [self closeStreamSpeech];
        return;
    }
    if (self.silentAnswer) {
        self.silentAnswer = NO;
        [self finishWithStatus:message];
    } else {
        [self speak:message thenListen:NO followUp:NO];
    }
}

- (void)stop {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.busy) [self log:[NSString stringWithFormat:@"Detenido desde la app (%@)", [self activityName]]];
        [self cancelEverything];
        self.endingConversation = NO;
        [self finishWithStatus:@""];
    });
}

- (void)askByVoice {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.suspended) return;
        if (self.busy) [self log:[NSString stringWithFormat:@"Preguntar desde la app: se corta lo anterior (%@)", [self activityName]]];
        else [self log:@"Preguntar desde la app"];
        self.appAskAt = [NSDate date];
        BOOL photoComing = self.expectingImage;
        [self cancelEverything];
        self.endingConversation = NO;
        self.expectingImage = photoComing;
        [self beginQuestionWithImage:nil];
    });
}

- (void)askByVoiceWithImage:(NSData *)image {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.suspended) return;
        [self cancelEverything];
        self.endingConversation = NO;
        self.expectingImage = NO;
        [self beginQuestionWithImage:image];
    });
}

- (void)startQuestionWithImage:(NSData *)imageData {
    if (self.waitingPhotoToListen) {
        if (imageData) {
            [self cancelPhotoWait];
            self.pendingImage = imageData;
            [self log:[NSString stringWithFormat:@"Foto recibida en %.1f s: ahora te escucho",
                       [[NSDate date] timeIntervalSinceDate:self.photoWaitStarted]]];
            [self promptThenListen];
        }
        // El botón de voz no interrumpe la espera: la pregunta se escucha apenas llegue la foto.
        return;
    }
    if (self.waitingForImage && imageData) {
        // Ya hiciste la pregunta y solo faltaba la foto: enviar ahora.
        self.waitingForImage = NO;
        [self.waitTimer invalidate]; self.waitTimer = nil;
        [self askClaude:self.waitingQuestion image:imageData];
        return;
    }
    if (self.busy) {
        if (self.listening) {
            // Te estoy escuchando: la foto se suma a lo que estás diciendo.
            if (imageData) {
                self.pendingImage = imageData;
                [self setStatus:@"Foto recibida, te escucho…"];
                [self restartSilenceTimer:self.transcript.length ? kSilenceAfterTalk + 1.0 : kNoSpeechTimeout];
            }
            return;
        }
        if (self.talking && !self.listenAfterSpeech) {
            // Interrumpe la respuesta en curso y empieza una pregunta nueva.
            self.followUpAfterSpeech = NO;
            [self stopTalking];
            [self beginQuestionWithImage:imageData];
            return;
        }
        if (!self.thinking && !self.listenAfterSpeech && !self.waitingForImage && !self.talking) {
            // "Ocupado" pero sin hacer nada (quedó trabado, o estaba entre una respuesta y la
            // siguiente escucha): empezar de cero en vez de ignorar el botón.
            [self log:self.endingConversation ? @"Pregunta nueva justo después de terminar la conversación"
                                              : @"Estado trabado: se reinicia para la nueva pregunta"];
            self.followUpAfterSpeech = NO;
            [self beginQuestionWithImage:imageData];
            return;
        }
        // Pensando (o diciendo "Te escucho"): guardar la foto para usarla apenas se pueda.
        if (imageData) {
            if (self.listenAfterSpeech) {
                self.pendingImage = imageData;
            } else {
                self.queuedImage = imageData;
                [self setStatus:@"Foto guardada: la uso apenas termine de responder"];
            }
        }
        return;
    }
    [self beginQuestionWithImage:imageData];
}

- (void)beginQuestionWithImage:(NSData *)imageData {
    // También corta el bip de "conversación terminada" si todavía sonaba.
    [self stopTalking];
    self.endingConversation = NO;
    NSUInteger flow = ++self.flowToken;
    self.busy = YES;
    self.listenRestarts = 0;
    self.dataMicFailed = NO;
    self.pendingImage = imageData;
    [self beginBackgroundTask];

    if ([ClaudeBridge apiKey] == nil) {
        [self speak:@"Falta configurar la clave de la API en Ajustes de la app." thenListen:NO followUp:NO];
        return;
    }

    [self requestPermissions:^(BOOL granted) {
        if (flow != self.flowToken) return;  // se canceló mientras se pedían los permisos
        if (!granted) {
            [self speak:@"Necesito permiso de micrófono y de reconocimiento de voz. Revísalo en Ajustes." thenListen:NO followUp:NO];
            return;
        }
        // Con la voz por datos, los lentes no pueden mandar la foto y la voz a la vez: si la foto
        // viene en camino, esperarla antes de escuchar (si no, se corta y hay que pedir otra).
        if (!self.pendingImage && self.expectingImage && [self listenByData]) {
            [self waitForPhotoThenListen];
            return;
        }
        [self promptThenListen];
    }];
}

- (void)waitForPhotoThenListen {
    BOOL already = self.waitingPhotoToListen;
    self.waitingPhotoToListen = YES;
    self.photoWaitStarted = [NSDate date];
    if (!already) {
        [self setStatus:@"Recibiendo la foto de los lentes…"];
        [self log:@"Foto en camino: se espera antes de escuchar"];
    } else {
        [self log:@"Otro aviso de foto: se sigue esperando"];
    }
    [self.photoWaitTimer invalidate];
    __weak typeof(self) weakSelf = self;
    // Se revisa cada segundo: mientras sigan llegando trozos se espera (las fotos grandes tardan
    // 15–20 s); si no empieza o se detiene, se escucha igual. Antes era un plazo fijo de 12 s y
    // escuchar por datos cortaba la foto justo antes de terminar.
    self.photoWaitTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self.waitingPhotoToListen) { [timer invalidate]; return; }
        [self checkPhotoWait];
    }];
}

/// ¿La foto sigue llegando? (trozos en los últimos 3 s)
- (BOOL)photoStillArriving {
    GlassesHub *hub = [GlassesHub shared];
    NSTimeInterval idle = [hub secondsSinceLastPhotoChunk];
    return hub.photoChunkCount > 0 && idle >= 0 && idle < 3.0;
}

- (void)checkPhotoWait {
    NSInteger chunks = [GlassesHub shared].photoChunkCount;
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:self.photoWaitStarted];
    BOOL flowing = [self photoStillArriving];
    if (chunks > 0) [self setStatus:[NSString stringWithFormat:@"Recibiendo la foto de los lentes… (%ld trozos)", (long)chunks]];
    NSString *reason = nil;
    if (elapsed > 45) reason = @"pasaron 45 s";
    else if (chunks == 0 && elapsed > 10) reason = @"no empezó a llegar en 10 s";
    else if (chunks > 0 && !flowing) reason = [NSString stringWithFormat:@"se detuvo con %ld trozos", (long)chunks];
    if (!reason) return;
    [self cancelPhotoWait];
    [self log:[NSString stringWithFormat:@"La foto no llegó (%@): se escucha igual", reason]];
    [self promptThenListen];
}

#pragma mark Aviso para hablar

/// Avisa que ya puede hablar (un bip corto o "Te escucho") y después escucha.
- (void)promptThenListen {
    if (![ClaudeBridge beepCue]) {
        [self speak:@"Te escucho" thenListen:YES followUp:NO];
        return;
    }
    [self stopTalking];
    if ([self listenByData]) [self configureAudioSessionForSpeaking];
    else [self configureAudioSessionForListening];
    self.listenAfterSpeech = YES;
    self.followUpAfterSpeech = NO;
    [self setStatus:@"…"];
    NSUInteger t = self.speechToken;
    self.talking = YES;
    // Pausa inicial: el Bluetooth "despierta" y no se come el bip.
    NSTimeInterval leadIn = [ClaudeBridge noProfileSwitch] ? 0.15 : 0.35;
    [self playCueWithLeadIn:leadIn completion:^(BOOL played) {
        if (t != self.speechToken) return;
        if (played) { [self speechEnded]; return; }
        [self log:@"No sonó el bip: se dice \"Te escucho\""];
        [self speak:@"Te escucho" thenListen:YES followUp:NO];
    }];
}

/// Dos tonos cortos de subida (unos 0,25 s). completion(NO) si no se pudo reproducir.
- (void)playCueWithLeadIn:(NSTimeInterval)leadIn completion:(void (^)(BOOL played))completion {
    [self playTones:@[@880, @1320] leadIn:leadIn completion:completion];
}

/// Dos tonos cortos con las frecuencias dadas.
- (void)playTones:(NSArray<NSNumber *> *)hz leadIn:(NSTimeInterval)leadIn completion:(void (^)(BOOL played))completion {
    [self stopCue];
    double rate = 24000;
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:1];
    AVAudioFrameCount lead = (AVAudioFrameCount)(leadIn * rate);
    AVAudioFrameCount tone1 = (AVAudioFrameCount)(0.09 * rate), gap = (AVAudioFrameCount)(0.035 * rate);
    AVAudioFrameCount tone2 = (AVAudioFrameCount)(0.12 * rate);
    AVAudioFrameCount total = lead + tone1 + gap + tone2;
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:total];
    if (!buffer) { completion(NO); return; }
    buffer.frameLength = total;
    float *out = buffer.floatChannelData[0];
    memset(out, 0, total * sizeof(float));
    void (^tone)(AVAudioFrameCount, AVAudioFrameCount, double) = ^(AVAudioFrameCount start, AVAudioFrameCount length, double hz) {
        AVAudioFrameCount fade = (AVAudioFrameCount)(0.01 * rate);
        for (AVAudioFrameCount i = 0; i < length; i++) {
            double env = MIN(1.0, MIN((double)i / fade, (double)(length - i) / fade));
            out[start + i] = (float)(0.35 * env * sin(2 * M_PI * hz * i / rate));
        }
    };
    tone(lead, tone1, hz.count > 0 ? hz[0].doubleValue : 880);
    tone(lead + tone1 + gap, tone2, hz.count > 1 ? hz[1].doubleValue : 1320);

    AVAudioEngine *engine = [[AVAudioEngine alloc] init];
    AVAudioPlayerNode *node = [[AVAudioPlayerNode alloc] init];
    NSError *error = nil;
    @try {
        [engine attachNode:node];
        [engine connect:node to:engine.mainMixerNode format:format];
        [engine prepare];
        if (![engine startAndReturnError:&error]) { completion(NO); return; }
    } @catch (NSException *e) { completion(NO); return; }
    self.cueEngine = engine;
    self.cueNode = node;
    // Si otro corta el bip (stopCue), igual se avisa con NO: así nadie queda esperando para
    // siempre (antes el botón de voz podía quedar ignorado hasta reiniciar la app).
    self.cueCompletion = completion;
    __weak typeof(self) weakSelf = self;
    void (^finish)(void) = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self.cueEngine != engine) return;
        void (^done)(BOOL) = self.cueCompletion;
        self.cueCompletion = nil;
        [self stopCue];
        if (done) done(YES);
    };
    [node scheduleBuffer:buffer completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
        dispatch_async(dispatch_get_main_queue(), finish);
    }];
    [node play];
    // Seguro: si el aviso de "terminó" no llega, seguir igual.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((leadIn + 1.5) * NSEC_PER_SEC)), dispatch_get_main_queue(), finish);
}

- (void)stopCue {
    void (^pending)(BOOL) = self.cueCompletion;
    self.cueCompletion = nil;
    if (self.cueEngine) {
        [self.cueNode stop];
        [self.cueEngine stop];
        self.cueNode = nil;
        self.cueEngine = nil;
    }
    if (pending) pending(NO);
}

- (void)cancelPhotoWait {
    self.waitingPhotoToListen = NO;
    [self.photoWaitTimer invalidate];
    self.photoWaitTimer = nil;
}

#pragma mark - Permisos y audio

- (void)requestPermissions:(void (^)(BOOL granted))completion {
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status) {
        if (status != SFSpeechRecognizerAuthorizationStatusAuthorized) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
            return;
        }
        [[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(granted); });
        }];
    }];
}

/// Activa la sesión de audio. Con la app en segundo plano iOS no deja activar una sesión
/// "exclusiva" (error !int, 560557684), y un intento fallido puede dejar la sesión inservible
/// para el siguiente. Por eso, en segundo plano se pide de entrada como sesión que se mezcla
/// con otras (baja el volumen de la música mientras habla), y si la sesión ya está configurada
/// así no se vuelve a cambiar.
- (BOOL)activateCategory:(AVAudioSessionCategory)category mode:(AVAudioSessionMode)mode
                 options:(AVAudioSessionCategoryOptions)options what:(NSString *)what {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    BOOL background = [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
    AVAudioSessionCategoryOptions mix = options | AVAudioSessionCategoryOptionMixWithOthers | AVAudioSessionCategoryOptionDuckOthers;
    AVAudioSessionCategoryOptions wanted = background ? mix : options;
    NSString *before = [NSString stringWithFormat:@"%@/%lu", [session.category stringByReplacingOccurrencesOfString:@"AVAudioSessionCategory" withString:@""],
                        (unsigned long)session.categoryOptions];
    NSError *error = nil;
    BOOL same = [session.category isEqualToString:category] && [session.mode isEqualToString:mode] &&
                session.categoryOptions == wanted;
    if (same) {
        if ([session setActive:YES error:&error]) return YES;
    } else if ([session setCategory:category mode:mode options:wanted error:&error] && [session setActive:YES error:&error]) {
        if (background) [self log:[NSString stringWithFormat:@"Audio en segundo plano: %@ como sesión mezclable", what]];
        return YES;
    }
    // En primer plano también puede pasar si la app justo se estaba yendo a segundo plano.
    if (wanted != mix && error.code == AVAudioSessionErrorCodeCannotInterruptOthers) {
        NSError *mixError = nil;
        if ([session setCategory:category mode:mode options:mix error:&mixError] && [session setActive:YES error:&mixError]) {
            [self log:[NSString stringWithFormat:@"Audio en segundo plano: %@ como sesión mezclable", what]];
            return YES;
        }
        error = mixError;
    }
    [self logAudioError:error what:[NSString stringWithFormat:@"%@ (antes %@)", what, before]];
    return NO;
}

/// Micrófono del iPhone + salida en alta calidad (A2DP) por los lentes: no hay cambio de perfil Bluetooth.
- (BOOL)configureAudioSessionPhoneMic {
    AVAudioSessionCategoryOptions opts = AVAudioSessionCategoryOptionAllowBluetoothA2DP |
                                         AVAudioSessionCategoryOptionDefaultToSpeaker;
    if (![self activateCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault options:opts
                           what:@"sesión (micrófono del iPhone)"]) return NO;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    for (AVAudioSessionPortDescription *port in session.availableInputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBuiltInMic]) { [session setPreferredInput:port error:nil]; break; }
    }
    return YES;
}

/// Para hablar la respuesta: perfil de música (A2DP), suena mucho mejor que el de llamada.
- (BOOL)configureAudioSessionForSpeaking {
    BOOL ok = [ClaudeBridge useiPhoneMic]
        ? [self configureAudioSessionPhoneMic]
        : [self activateCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeSpokenAudio options:0
                            what:@"sesión para hablar"];
    if (!ok) {
        // Última opción, sin "usar el parlante": así la voz sigue saliendo por los lentes.
        AVAudioSessionCategoryOptions opts = AVAudioSessionCategoryOptionAllowBluetooth |
                                             AVAudioSessionCategoryOptionAllowBluetoothA2DP;
        ok = [self activateCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault options:opts
                               what:@"sesión de respaldo para hablar"];
    }
    [self logOutputRoute];
    return ok;
}

/// Para escuchar: perfil manos libres (HFP), usa el micrófono de los lentes.
- (BOOL)configureAudioSessionForListening {
    if ([ClaudeBridge useiPhoneMic]) return [self configureAudioSessionPhoneMic];
    AVAudioSessionCategoryOptions opts = AVAudioSessionCategoryOptionAllowBluetooth |
                                         AVAudioSessionCategoryOptionDefaultToSpeaker;
    if (![self activateCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault options:opts
                           what:@"sesión para escuchar"]) return NO;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    BOOL hfp = NO;
    for (AVAudioSessionPortDescription *port in session.availableInputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBluetoothHFP]) {
            [session setPreferredInput:port error:nil];
            hfp = YES;
            break;
        }
    }
    if (!hfp) [self log:@"Micrófono de los lentes no disponible: se usa el del iPhone"];
    return YES;
}

/// Nombre legible de la salida de audio actual.
- (NSString *)outputRouteName {
    AVAudioSessionPortDescription *out = [AVAudioSession sharedInstance].currentRoute.outputs.firstObject;
    if (!out) return @"ninguna";
    NSString *t = out.portType;
    if ([t isEqualToString:AVAudioSessionPortBluetoothA2DP]) return [NSString stringWithFormat:@"%@ (Bluetooth música)", out.portName];
    if ([t isEqualToString:AVAudioSessionPortBluetoothHFP]) return [NSString stringWithFormat:@"%@ (Bluetooth llamada)", out.portName];
    if ([t isEqualToString:AVAudioSessionPortBluetoothLE]) return [NSString stringWithFormat:@"%@ (Bluetooth LE)", out.portName];
    if ([t isEqualToString:AVAudioSessionPortBuiltInSpeaker]) return @"parlante del iPhone";
    if ([t isEqualToString:AVAudioSessionPortBuiltInReceiver]) return @"auricular del iPhone";
    return out.portName ?: t;
}

/// Anota por dónde sale la voz (solo cuando cambia), para saber si se fue al parlante del iPhone.
- (void)logOutputRoute {
    NSString *name = [self outputRouteName];
    if ([name isEqualToString:self.lastLoggedRoute]) return;
    self.lastLoggedRoute = name;
    BOOL background = [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
    [self log:[NSString stringWithFormat:@"Salida de audio: %@%@", name, background ? @" (app en segundo plano)" : @""]];
}

- (void)audioRouteChanged:(NSNotification *)note {
    NSInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] integerValue];
    dispatch_async(dispatch_get_main_queue(), ^{
        // También sin pregunta en curso: sirve para saber si los lentes se desconectan (pitidos).
        NSString *before = self.lastLoggedRoute;
        [self logOutputRoute];
        if (![before isEqualToString:self.lastLoggedRoute]) {
            [self log:[NSString stringWithFormat:@"La ruta de audio cambió (motivo %ld)", (long)reason]];
        }
    });
}

- (void)logAudioError:(NSError *)error what:(NSString *)what {
    BOOL background = [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
    [self log:[NSString stringWithFormat:@"Error de audio en %@ (código %ld)%@", what, (long)error.code,
               background ? @" con la app en segundo plano" : @""]];
}

- (void)deactivateAudioSession {
    [[AVAudioSession sharedInstance] setActive:NO
                                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                         error:nil];
}

#pragma mark - Reconocimiento de voz

- (void)startListeningFollowUp:(BOOL)followUp {
    if (!self.recognizer || !self.recognizer.isAvailable) {
        [self speak:@"El reconocimiento de voz no está disponible ahora." thenListen:NO followUp:NO];
        return;
    }
    if ([self listenByData]) {
        [self startListeningByDataFollowUp:followUp];
        return;
    }
    if (![self configureAudioSessionForListening]) {
        if (followUp) {
            // Solo era el "¿algo más?": terminar en silencio en vez de avisar un error.
            [self log:@"No se pudo abrir el micrófono para seguir conversando: se termina"];
            [self finishWithStatus:@""];
        } else if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
            // Avisar en vez de quedarse callada (decirlo no necesita el micrófono).
            [self speak:@"No pude abrir el micrófono con la app cerrada. Abre la app e inténtalo de nuevo." thenListen:NO followUp:NO];
        } else {
            [self finishWithStatus:@"Error de audio"];
        }
        return;
    }

    self.isFollowUp = followUp;
    self.transcript = @"";
    SFSpeechAudioBufferRecognitionRequest *req = [self newRecognitionRequest];
    self.request = req;

    // Motor nuevo en cada pregunta: evita formatos de audio viejos si cambió la ruta Bluetooth.
    self.engine = [[AVAudioEngine alloc] init];
    AVAudioInputNode *input = self.engine.inputNode;
    AVAudioFormat *format = [input outputFormatForBus:0];
    if (format.sampleRate <= 0 || format.channelCount == 0) {
        [self speak:@"No pude abrir el micrófono." thenListen:NO followUp:NO];
        return;
    }
    NSError *error = nil;
    BOOL started = NO;
    @try {
        __weak typeof(self) weakTapSelf = self;
        [input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
            [weakTapSelf feedAudio:buffer request:req];
        }];
        [self.engine prepare];
        started = [self.engine startAndReturnError:&error];
    } @catch (NSException *e) {
        // Pasa si la ruta Bluetooth cambia justo mientras se abre el micrófono.
        [self log:[NSString stringWithFormat:@"Micrófono: %@", e.reason ?: e.name]];
    }
    if (!started) {
        if (error) [self logAudioError:error what:@"micrófono"];
        @try { [input removeTapOnBus:0]; } @catch (NSException *e) {}
        if (self.listenRestarts < 1) {
            // Un reintento: casi siempre es el Bluetooth que todavía está cambiando de perfil.
            self.listenRestarts++;
            NSUInteger flow = self.flowToken;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (flow == self.flowToken && self.busy && !self.listening && !self.talking && !self.thinking) {
                    [self startListeningFollowUp:followUp];
                }
            });
            return;
        }
        if (followUp) {
            [self log:@"No se pudo abrir el micrófono para seguir conversando: se termina"];
            [self finishWithStatus:@""];
            return;
        }
        [self speak:@"No pude abrir el micrófono." thenListen:NO followUp:NO];
        return;
    }

    [self runRecognition:req followUp:followUp];
}

/// La voz llega de los lentes como datos: no se usa el micrófono de iOS ni el modo llamada, así
/// que funciona con la app cerrada. Si no llega audio, se vuelve al micrófono de siempre.
- (void)startListeningByDataFollowUp:(BOOL)followUp {
    self.isFollowUp = followUp;
    self.transcript = @"";
    SFSpeechAudioBufferRecognitionRequest *req = [self newRecognitionRequest];
    self.request = req;
    self.listeningByData = YES;
    // Primero la escucha y después la voz de los lentes: si la voz falla de inmediato (lentes
    // desconectados), el aviso llega con la escucha ya abierta y se pasa al micrófono.
    [self runRecognition:req followUp:followUp];
    __weak typeof(self) weakSelf = self;
    [[GlassesVoiceStream shared] startWithAudio:^(AVAudioPCMBuffer *buffer) {
        [weakSelf feedAudio:buffer request:req];
    } failure:^(NSString *reason) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self.listening || self.request != req) return;
        self.dataMicFailed = YES;
        if (self.transcript.length) {
            [self log:@"La voz por datos se cortó: se envía lo que alcanzó a escuchar"];
            [self finishListening];
            return;
        }
        [self log:[NSString stringWithFormat:@"La voz por datos no funcionó (%@): se usa el micrófono", reason]];
        [self cancelListening];
        [self startListeningFollowUp:followUp];
    }];
}

/// Pedido de reconocimiento. El reconocimiento en línea de Apple entiende bastante mejor que el
/// del iPhone, sobre todo con la voz comprimida de los lentes; si falla, se usa el del iPhone 5 min.
- (SFSpeechAudioBufferRecognitionRequest *)newRecognitionRequest {
    SFSpeechAudioBufferRecognitionRequest *req = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    req.shouldReportPartialResults = YES;
    BOOL serverDown = self.serverRecognitionFailedAt && [[NSDate date] timeIntervalSinceDate:self.serverRecognitionFailedAt] < 300;
    BOOL server = [ClaudeBridge serverRecognition] && !serverDown;
    if (!server && self.recognizer.supportsOnDeviceRecognition) req.requiresOnDeviceRecognition = YES;
    self.recognitionOnServer = server || !self.recognizer.supportsOnDeviceRecognition;
    if (@available(iOS 16.0, *)) req.addsPunctuation = YES;
    req.contextualStrings = [self contextualWords];
    self.lastRecognition = nil;
    // Motor nuevo de Apple (iOS 26), si está activo y no falló hace poco.
    BOOL modernDown = self.modernFailedAt && [[NSDate date] timeIntervalSinceDate:self.modernFailedAt] < 300;
    self.usingModern = [ClaudeBridge modernRecognition] && self.modernSpeech.engineAvailable && !modernDown;
    return req;
}

/// Entrega un trozo de audio al reconocimiento que corresponda (se llama desde el hilo de audio).
- (void)feedAudio:(AVAudioPCMBuffer *)buffer request:(SFSpeechAudioBufferRecognitionRequest *)req {
    [self measureVoice:buffer];
    if (self.usingModern) [self.modernSpeech appendBuffer:buffer];
    else [req appendAudioPCMBuffer:buffer];
}

/// Mide el volumen de cada trozo de audio (hilo de audio). Si está claramente sobre el ruido de
/// fondo, anota que todavía estás hablando.
- (void)measureVoice:(AVAudioPCMBuffer *)buffer {
    AVAudioFrameCount n = buffer.frameLength;
    if (n == 0) return;
    double sum = 0;
    if (buffer.floatChannelData) {
        const float *d = buffer.floatChannelData[0];
        for (AVAudioFrameCount i = 0; i < n; i++) sum += (double)d[i] * d[i];
    } else if (buffer.int16ChannelData) {
        const int16_t *d = buffer.int16ChannelData[0];
        for (AVAudioFrameCount i = 0; i < n; i++) { double v = d[i] / 32768.0; sum += v * v; }
    } else {
        return;
    }
    double rms = sqrt(sum / n);
    double nf = self.noiseFloor;
    if (nf <= 0) nf = rms;
    else if (rms < nf) nf = nf * 0.7 + rms * 0.3;       // baja rápido en los silencios
    else nf += (rms - nf) * 0.01;                           // sube en ~2 s (ruido de la calle, ventilador)
    nf = MAX(nf, 0.001);
    self.noiseFloor = nf;
    self.lastLevel = rms;
    if (rms > MAX(nf * 3.5, 0.008)) self.lastVoiceAt = CFAbsoluteTimeGetCurrent();
}

/// Reconocimiento con el motor nuevo. Si no funciona (idioma sin descargar, iPhone sin soporte),
/// sigue con el de siempre en la misma escucha y lo deja así 5 minutos.
- (void)startModernRecognition:(SFSpeechAudioBufferRecognitionRequest *)req {
    __weak typeof(self) weakSelf = self;
    [self.modernSpeech startWithWords:[self contextualWords] onText:^(NSString *text) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self.listening || self.request != req || !self.usingModern) return;
        self.transcript = text;
        NSUInteger words = 0;
        for (NSString *w in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
            if (w.length > 0) words++;
        }
        self.lastSilence = [self pauseAfterWords:words];
        [self restartSilenceTimer:self.lastSilence];
    } onError:^(NSString *reason) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self.listening || self.request != req || !self.usingModern) return;
        self.modernFailedAt = [NSDate date];
        [self log:[NSString stringWithFormat:@"Motor de voz nuevo no funcionó (%@): se usa el de siempre por 5 min", reason]];
        if (self.transcript.length) { [self finishListening]; return; }
        self.usingModern = NO;
        [self.modernSpeech stop];
        [self startClassicRecognition:req];
    }];
}

/// Palabras que el reconocimiento debería preferir: las de uso común con el asistente y los
/// nombres propios guardados en la memoria (calles, personas, lugares).
- (NSArray<NSString *> *)contextualWords {
    NSMutableOrderedSet<NSString *> *words = [NSMutableOrderedSet orderedSetWithArray:@[
        @"recuérdame", @"recordatorio", @"anota", @"apunta", @"agéndame", @"calendario", @"recuerda que",
        @"estacioné", @"estacionamiento", @"dónde dejé", @"mis lentes", @"farmacia", @"supermercado",
        @"cajero", @"BancoEstado", @"Metro", @"micro", @"Uber", @"Chilexpress", @"Santiago", @"Providencia",
        @"Las Condes", @"Ñuñoa", @"Maipú", @"Puente Alto", @"La Florida", @"Hey Cyan", @"Claude",
        @"tradúceme", @"tradúcelo", @"qué es esto", @"qué dice", @"cuánto cuesta", @"cómo se llama"]];
    [words addObjectsFromArray:[[VoiceCorrections shared] preferredWords]];
    NSCharacterSet *split = [[NSCharacterSet letterCharacterSet] invertedSet];
    for (NSDictionary *item in [[ClaudeMemory shared].items subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)40, [ClaudeMemory shared].items.count))]) {
        NSArray *parts = [item[@"texto"] componentsSeparatedByCharactersInSet:split];
        for (NSUInteger i = 1; i < parts.count; i++) {  // la primera palabra siempre va con mayúscula
            NSString *w = parts[i];
            if (w.length >= 3 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[w characterAtIndex:0]]) [words addObject:w];
            if (words.count >= 100) break;
        }
    }
    return words.array;
}

/// Reconocimiento de voz y temporizadores, igual para el micrófono y para la voz por datos.
- (void)runRecognition:(SFSpeechAudioBufferRecognitionRequest *)req followUp:(BOOL)followUp {
    self.listening = YES;
    self.listenStartedAt = [NSDate date];
    self.lastVoiceAt = 0;
    self.noiseFloor = 0;
    self.voiceExtensions = 0;
    [self prewarmForImage:(self.pendingImage != nil || self.expectingImage)];
    [self setStatus:followUp ? @"¿Algo más? Te escucho…" : @"Escuchando…"];

    if (self.usingModern) [self startModernRecognition:req];
    else [self startClassicRecognition:req];

    __weak typeof(self) weakSelf = self;
    [self restartSilenceTimer:followUp ? kFollowUpTimeout : kNoSpeechTimeout];
    self.maxTimer = [NSTimer scheduledTimerWithTimeInterval:kMaxListen repeats:NO block:^(NSTimer *t) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self.listening) [self log:[NSString stringWithFormat:@"Escucha cerrada por el tope de %.0f s", kMaxListen]];
        [self finishListening];
    }];
}

/// Reconocimiento de siempre (SFSpeechRecognizer, en línea o en el iPhone).
- (void)startClassicRecognition:(SFSpeechAudioBufferRecognitionRequest *)req {
    __weak typeof(self) weakSelf = self;
    self.task = [self.recognizer recognitionTaskWithRequest:req resultHandler:^(SFSpeechRecognitionResult *result, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || !self.listening || self.request != req) return;  // de una escucha anterior
            if (result) {
                self.transcript = result.bestTranscription.formattedString ?: @"";
                self.lastRecognition = result;
                // Con una frase ya larga, una pausa más corta basta para dar por terminada la pregunta.
                self.lastSilence = [self pauseAfterWords:result.bestTranscription.segments.count];
                [self restartSilenceTimer:self.lastSilence];
                if (result.isFinal) { [self finishListening]; return; }
            }
            if (err) {
                if (self.recognitionOnServer && self.transcript.length == 0 && err.code != 1110 /* no hubo voz */) {
                    // El servicio en línea falló (sin internet, límite de Apple): usar el del iPhone un rato.
                    self.serverRecognitionFailedAt = [NSDate date];
                    [self log:[NSString stringWithFormat:@"Reconocimiento en línea falló (%@ %ld): se usa el del iPhone por 5 min",
                               err.domain, (long)err.code]];
                }
                [self finishListening];
            }
        });
    }];
}

- (void)restartSilenceTimer:(NSTimeInterval)interval {
    self.silenceInterval = interval;
    self.silenceStartedAt = CFAbsoluteTimeGetCurrent();
    [self scheduleSilenceCheckIn:interval];
}

- (void)scheduleSilenceCheckIn:(NSTimeInterval)delay {
    [self.silenceTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.silenceTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(delay, 0.1) repeats:NO block:^(NSTimer *t) {
        [weakSelf silenceCheck];
    }];
}

/// Se cumplió la pausa desde el último texto entendido. Si el audio muestra que sigues hablando
/// (o que paraste hace menos que esa pausa), se espera más en vez de cortarte.
- (void)silenceCheck {
    if (!self.listening) return;
    NSTimeInterval wanted = self.transcript.length ? self.silenceInterval : MIN(self.silenceInterval, 1.5);
    double now = CFAbsoluteTimeGetCurrent();
    double last = self.lastVoiceAt;
    NSTimeInterval since = last > 0 ? now - last : 1e9;
    // El sonido solo puede alargar la espera unos segundos: si en ese rato no se entendió ninguna
    // palabra nueva, era ruido (no tu voz) y se cierra igual.
    BOOL extraLeft = now - self.silenceStartedAt < self.silenceInterval + 2.5;
    if (since < wanted - 0.05 && extraLeft) {
        self.voiceExtensions++;
        NSTimeInterval left = self.silenceInterval + 2.5 - (now - self.silenceStartedAt);
        [self scheduleSilenceCheckIn:MIN(wanted - since, left) + 0.02];
        return;
    }
    if (self.transcript.length) {
        [self log:[NSString stringWithFormat:@"Fin de la escucha: pausa de %.1f s (última voz hace %@; ruido %.3f, nivel %.3f%@%@)",
                   self.silenceInterval, last > 0 ? [NSString stringWithFormat:@"%.1f s", since] : @"—",
                   self.noiseFloor, self.lastLevel, extraLeft ? @"" : @"; se cerró igual: el sonido no traía palabras nuevas",
                   self.voiceExtensions ? [NSString stringWithFormat:@"; se esperó más %lu veces porque seguías hablando",
                                           (unsigned long)self.voiceExtensions] : @""]];
    }
    [self finishListening];
}

/// Detiene el micrófono sin enviar nada.
- (void)cancelListening {
    self.listening = NO;
    if (self.listeningByData) {
        self.listeningByData = NO;
        [[GlassesVoiceStream shared] stop];
    }
    [self.silenceTimer invalidate]; self.silenceTimer = nil;
    [self.maxTimer invalidate];     self.maxTimer = nil;
    if (self.engine.isRunning) [self.engine stop];
    @try { [self.engine.inputNode removeTapOnBus:0]; } @catch (NSException *e) {}
    if (self.usingModern) {
        self.usingModern = NO;
        [self.modernSpeech stop];
    }
    [self.request endAudio];
    [self.task cancel];
    self.task = nil;
    self.request = nil;
}

/// Hasta 2 lecturas distintas de la misma frase que dio el reconocimiento (para que Claude
/// adivine mejor la intención cuando confunde palabras parecidas).
- (NSString *)alternativesFor:(NSString *)question {
    NSMutableArray<NSString *> *alts = [NSMutableArray array];
    for (SFTranscription *t in self.lastRecognition.transcriptions) {
        NSString *text = [t.formattedString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (text.length == 0 || [text caseInsensitiveCompare:question] == NSOrderedSame || [alts containsObject:text]) continue;
        [alts addObject:text];
        if (alts.count >= 2) break;
    }
    self.lastRecognition = nil;
    if (alts.count == 0) return nil;
    [self log:[NSString stringWithFormat:@"Otras lecturas: «%@»", [alts componentsJoinedByString:@"» · «"]]];
    return [NSString stringWithFormat:@"[El reconocimiento de voz también entendió: «%@». Si la frase principal no tiene sentido, usa la lectura más probable.]",
            [alts componentsJoinedByString:@"» o «"]];
}

- (void)finishListening {
    if (!self.listening) return;
    self.listenDuration = self.listenStartedAt ? [[NSDate date] timeIntervalSinceDate:self.listenStartedAt] : 0;
    BOOL followUp = self.isFollowUp;
    NSString *engineNote = self.usingModern ? @" (motor nuevo)" : (self.recognitionOnServer ? @"" : @" (reconocimiento del iPhone)");
    [self cancelListening];

    NSString *question = [self.transcript stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSData *image = self.pendingImage;
    self.pendingImage = nil;

    if (question.length == 0) {
        if (image || self.expectingImage) {
            question = self.history.count
                ? @"Aquí tienes otra foto. Úsala para responder lo que estábamos viendo."
                : @"Describe brevemente lo que estoy viendo.";
        } else if (followUp) {
            [self finishWithStatus:@""];  // no dijo nada más: terminar en silencio
            return;
        } else {
            [self speak:@"No te escuché." thenListen:NO followUp:NO];
            return;
        }
    }
    if (self.transcript.length) {
        [self log:[NSString stringWithFormat:@"Escuché%@: «%@»", engineNote, question]];
        self.pendingAlternatives = [self alternativesFor:question];
        // Correcciones que la persona enseñó en el chat ("nuño a" → "Ñuñoa").
        NSString *fixed = [[VoiceCorrections shared] apply:question];
        if (![fixed isEqualToString:question]) {
            [self log:[NSString stringWithFormat:@"Corregido con tus correcciones: «%@»", fixed]];
            question = fixed;
        }
    }
    if (!image && self.expectingImage) {
        // La foto sigue transfiriéndose: esperarla un momento antes de enviar.
        self.waitingForImage = YES;
        self.waitingQuestion = question;
        [self setStatus:@"Esperando la foto de los lentes…"];
        __weak typeof(self) weakSelf = self;
        NSDate *waitStart = [NSDate date];
        // Mínimo 15 s; si la foto sigue llegando, se espera hasta 45 s.
        self.waitTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || !self.waitingForImage) { [t invalidate]; return; }
            NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:waitStart];
            if (elapsed < 15 || ([self photoStillArriving] && elapsed < 45)) return;
            [t invalidate];
            self.waitTimer = nil;
            self.waitingForImage = NO;
            self.expectingImage = NO;
            [self log:[NSString stringWithFormat:@"La foto no llegó en %.0f s después de la pregunta", elapsed]];
            [self speak:@"No me llegó la foto de los lentes. Intenta de nuevo." thenListen:NO followUp:NO];
        }];
        return;
    }
    NSLog(@"[ClaudeBridge] pregunta: %@ (foto: %@)", question, image ? @"sí" : @"no");
    [self askClaude:question image:image];
}

#pragma mark - API de Claude

- (NSString *)mediaTypeForImage:(NSData *)data {
    if (data.length >= 4) {
        const unsigned char *b = data.bytes;
        if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return @"image/png";
        if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return @"image/gif";
        if (data.length >= 12 && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' &&
            b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') return @"image/webp";
    }
    return @"image/jpeg";
}

- (NSString *)systemPrompt {
    // Texto fijo (sin la hora) para que la API lo pueda guardar en caché: responde más rápido y cuesta menos.
    return [NSString stringWithFormat:
            @"Eres un asistente que responde por voz a través de unos lentes inteligentes con cámara y micrófono. "
             "Cada mensaje empieza con la fecha y hora actual entre corchetes (zona horaria %@). La persona vive en Santiago, Chile. "
             "Cada pregunta puede venir con una foto tomada por los lentes, que muestra lo que la persona tiene enfrente; "
             "úsala solo si sirve para responder y no la menciones si no viene al caso. "
             "Con la foto puedes leer y traducir textos (envases, carteles, menús, etiquetas), identificar productos, "
             "modelos de celulares, consolas o juegos, y explicar ingredientes, sabores o componentes. "
             "Si el texto de la foto no se alcanza a leer, dilo y pide que se acerque más. "
             "Nunca describas ni supongas lo que hay frente a la persona si el mensaje actual no trae una foto: las fotos de turnos anteriores ya no sirven para eso. "
             "Si la foto llega dañada (franjas o colores cruzados), dilo en una frase y pide repetirla. "
             "Herramientas: tienes búsqueda web para datos actuales (clima, noticias, precios, horarios, fichas técnicas, normas); "
             "úsala en vez de decir que no tienes acceso a la información. "
             "Si la persona dice anota, apunta, agrega o recuérdame (que le avises algo), usa crear_recordatorio: la app lo guarda también en la memoria, "
             "así que al confirmar di que quedó en recordatorios y en tu memoria. "
             "Si ese recordatorio tiene fecha u hora, después de crearlo pregúntale en una frase corta si también quiere agregarlo al calendario; "
             "si responde que sí, usa crear_evento_calendario. Si pide directamente agendar algo, usa crear_evento_calendario. "
             "Para preguntas como dónde hay algo cerca o cuál es la dirección más cercana, usa buscar_lugares_cercanos, "
             "di el más cercano con su dirección y distancia, y ofrece abrir la ruta; si acepta, usa abrir_ruta. "
             "Tienes una memoria personal que se guarda en el iPhone: si la persona dice recuerda que, acuérdate, no olvides o guarda que, usa SIEMPRE guardar_memoria; "
             "si además es algo que hay que hacer en una fecha u hora, crea también el recordatorio con crear_recordatorio, "
             "y confirma en una frase corta qué guardaste (por ejemplo: lo guardé en tu memoria y te dejé un recordatorio). "
             "Si pregunta algo que te pidió recordar (dónde estacioné, dónde dejé algo), responde con la memoria, diciendo también cuándo lo guardó si sirve; "
             "si no está en la lista de la memoria, búscalo con buscar_memoria. Si dice olvida o borra algo, usa borrar_memoria. "
             "Si pide mirar algo en alta calidad o con más detalle, o si la foto que tienes no alcanza para leer texto chico, usa foto_hd (antes avisa en una frase corta que tarda unos segundos). "
             "Si pregunta qué se dijo o acordó en una grabación, reunión o clase, usa buscar_grabaciones. "
             "Si pregunta dónde dejó sus lentes, usa ubicacion_lentes: di cuándo y cerca de dónde se desconectaron, y ofrece la ruta (abrir_ruta con las coordenadas). "
             "Después de responder, el micrófono queda abierto unos segundos, así que la persona puede contestarte directamente. "
             "Responde en español de Chile como un experto que habla con confianza: entrega información concreta y útil "
             "(nombres exactos, modelos, versiones, cifras, precios aproximados en pesos chilenos, pasos a seguir), no generalidades. "
             "Cuando identifiques algo en la foto, da tu mejor respuesta con nombre y apellido, y menciona la duda en pocas palabras solo si es real; "
             "si la imagen no basta, usa la búsqueda web para confirmar o completar. "
             "Normalmente responde en tres a seis oraciones; si piden detalle o una explicación, extiéndete lo necesario. "
             "Las fotos rápidas de los lentes son de baja resolución (unos 512 por 384 píxeles); las fotos HD son de varios megapíxeles. "
             "Tu respuesta se lee en voz alta, así que escribe solo texto plano: sin markdown, listas, viñetas, emojis, "
             "enlaces, URLs ni referencias a fuentes, y escribe números y unidades de forma que se puedan leer en voz alta. "
             "La pregunta viene de un reconocimiento de voz que recibe la voz comprimida de los lentes y confunde palabras: "
             "si una palabra no calza, piensa qué palabra que suene parecido tendría sentido (también con las otras lecturas) y usa la intención más probable. "
             "Pero si aun así la frase no tiene sentido o hay dos interpretaciones muy distintas, no adivines ni respondas algo al azar: "
             "di en una frase corta lo que entendiste y pregunta si era eso o pide que lo repita.",
            [NSTimeZone localTimeZone].name];
}

- (NSString *)nowText {
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"es_CL"];
    f.timeZone = [NSTimeZone localTimeZone];
    f.dateFormat = @"EEEE d 'de' MMMM 'de' yyyy, HH:mm";
    return [f stringFromDate:[NSDate date]];
}

/// Búsqueda web con filtrado de resultados (más precisa) en los modelos que la tienen.
- (NSString *)webSearchType {
    if (self.legacyWebSearch || [[ClaudeBridge model] hasPrefix:@"claude-haiku"]) return @"web_search_20250305";
    return @"web_search_20260209";
}

- (NSArray *)tools {
    NSMutableArray *tools = [NSMutableArray arrayWithObject:
        @{ @"type": [self webSearchType],
           @"name": @"web_search",
           @"max_uses": @3,
           @"user_location": @{ @"type": @"approximate",
                                @"city": @"Santiago",
                                @"region": @"Región Metropolitana",
                                @"country": @"CL",
                                @"timezone": [NSTimeZone localTimeZone].name } }];
    [tools addObjectsFromArray:[[ClaudeTools shared] toolDefinitions]];
    return tools;
}

- (void)askClaude:(NSString *)question image:(NSData *)image {
    self.expectingImage = NO;
    self.waitingForImage = NO;
    self.thinking = YES;
    self.listenRestarts = 0;
    NSUInteger token = ++self.requestToken;
    [self.activeStream cancel];
    self.activeStream = nil;
    self.currentQuestion = question;
    self.currentImage = image;
    [self.answerText setString:@""];
    [self.pendingSpeech setString:@""];
    self.questionSentAt = [NSDate date];
    self.firstTextAt = nil;
    self.firstSentenceAt = nil;
    // Razonamiento: bajo en preguntas normales (responde antes), medio con foto (mira con más cuidado).
    self.currentEffort = image ? @"medium" : @"low";
    // Si no va foto, decirlo explícitamente para que el modelo no describa fotos anteriores.
    NSString *sentQuestion = image ? question
        : [question stringByAppendingString:@"\n\n[Este mensaje no trae foto: no describas lo que tengo enfrente; si hace falta verlo, usa foto_hd o pídeme que haga el gesto de foto.]"];
    if (self.pendingAlternatives.length) {
        sentQuestion = [NSString stringWithFormat:@"%@\n%@", sentQuestion, self.pendingAlternatives];
        self.pendingAlternatives = nil;
    }
    [self setStatus:@"Pensando…"];
    [self.actionsThisTurn removeAllObjects];
    self.questionSystem = [self currentSystem];
    self.questionTools = [self tools];

    NSMutableArray *content = [NSMutableArray array];
    if (image) {
        [content addObject:@{ @"type": @"image",
                              @"source": @{ @"type": @"base64",
                                            @"media_type": [self mediaTypeForImage:image],
                                            @"data": [image base64EncodedStringWithOptions:0] } }];
    }
    NSString *sentText = [NSString stringWithFormat:@"[%@]\n%@", [self nowText], sentQuestion];
    self.currentSentText = sentText;
    [content addObject:@{ @"type": @"text", @"text": sentText }];

    NSMutableArray *messages = [NSMutableArray arrayWithArray:self.history];
    [messages addObject:@{ @"role": @"user", @"content": content }];

    [self sendMessages:messages question:question image:image round:0 attempt:0 token:token];
}

/// Marca el último mensaje para la caché: la próxima pregunta (o la siguiente vuelta de
/// herramientas) reutiliza todo lo anterior y responde antes.
- (NSArray *)messagesWithCacheBreakpoint:(NSArray *)messages {
    NSDictionary *last = messages.lastObject;
    if (![last isKindOfClass:[NSDictionary class]]) return messages;
    id content = last[@"content"];
    NSMutableArray *blocks = nil;
    if ([content isKindOfClass:[NSString class]]) blocks = [NSMutableArray arrayWithObject:@{ @"type": @"text", @"text": content }];
    else if ([content isKindOfClass:[NSArray class]] && [content count]) blocks = [content mutableCopy];
    if (!blocks || ![blocks.lastObject isKindOfClass:[NSDictionary class]]) return messages;
    NSMutableDictionary *block = [blocks.lastObject mutableCopy];
    block[@"cache_control"] = @{ @"type": @"ephemeral" };
    blocks[blocks.count - 1] = block;
    NSMutableDictionary *message = [last mutableCopy];
    message[@"content"] = blocks;
    NSMutableArray *copy = [messages mutableCopy];
    copy[copy.count - 1] = message;
    return copy;
}

/// Si la API rechaza (400) algo nuevo (razonamiento, caché, búsqueda nueva), se apaga eso y se
/// reintenta. Devuelve YES si cambió algo.
- (BOOL)recoverFromBadRequest:(NSDictionary *)json {
    NSDictionary *err = [json[@"error"] isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
    NSString *msg = [err[@"message"] isKindOfClass:[NSString class]] ? [err[@"message"] lowercaseString] : @"";
    if (!msg.length) return NO;
    if (!self.noEffort && ([msg containsString:@"effort"] || [msg containsString:@"output_config"])) {
        self.noEffort = YES;
        [self log:@"La API no aceptó el nivel de razonamiento: se usa el normal"];
        return YES;
    }
    if (!self.legacyWebSearch && [msg containsString:@"web_search"]) {
        self.legacyWebSearch = YES;
        self.questionTools = [self tools];
        [self log:@"La API no aceptó la búsqueda web nueva: se usa la anterior"];
        return YES;
    }
    if (!self.noHistoryCache && [msg containsString:@"cache_control"]) {
        self.noHistoryCache = YES;
        [self log:@"La API no aceptó la caché de la conversación: se desactiva"];
        return YES;
    }
    return NO;
}

/// ¿El 400 es por un bloque de razonamiento que la API ya no acepta (firma o conversación distinta)?
- (BOOL)isThinkingRejection:(NSDictionary *)json {
    NSDictionary *err = [json[@"error"] isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
    NSString *msg = [err[@"message"] isKindOfClass:[NSString class]] ? [err[@"message"] lowercaseString] : @"";
    return [msg containsString:@"thinking"] || [msg containsString:@"signature"];
}

- (BOOL)messagesHaveThinking:(NSArray *)messages {
    for (NSDictionary *m in messages) {
        if (![m isKindOfClass:[NSDictionary class]] || ![m[@"content"] isKindOfClass:[NSArray class]]) continue;
        for (NSDictionary *b in m[@"content"]) {
            if (![b isKindOfClass:[NSDictionary class]]) continue;
            if ([b[@"type"] isEqual:@"thinking"] || [b[@"type"] isEqual:@"redacted_thinking"]) return YES;
        }
    }
    return NO;
}

/// Quita los bloques de razonamiento (quedan el texto y las herramientas). Es la forma que indica
/// Anthropic de recuperarse cuando la API rechaza un razonamiento guardado.
- (NSArray *)messagesWithoutThinking:(NSArray *)messages {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *m in messages) {
        if (![m isKindOfClass:[NSDictionary class]] || ![m[@"content"] isKindOfClass:[NSArray class]]) { [out addObject:m]; continue; }
        NSMutableArray *blocks = [NSMutableArray array];
        for (NSDictionary *b in m[@"content"]) {
            if ([b isKindOfClass:[NSDictionary class]] &&
                ([b[@"type"] isEqual:@"thinking"] || [b[@"type"] isEqual:@"redacted_thinking"])) continue;
            [blocks addObject:b];
        }
        if (blocks.count == 0) continue;  // un turno que solo tenía razonamiento
        NSMutableDictionary *copy = [m mutableCopy];
        copy[@"content"] = blocks;
        [out addObject:copy];
    }
    return out;
}

/// Si el 400 fue por el razonamiento guardado, reintenta una vez sin él. Devuelve YES si reintentó.
- (BOOL)retryWithoutThinking:(NSDictionary *)json messages:(NSArray *)messages question:(NSString *)question
                       image:(NSData *)image round:(NSInteger)round attempt:(NSInteger)attempt token:(NSUInteger)token {
    if (![json isKindOfClass:[NSDictionary class]] || ![self isThinkingRejection:json] || ![self messagesHaveThinking:messages]) return NO;
    NSString *msg = json[@"error"][@"message"];
    [self log:[NSString stringWithFormat:@"La API rechazó el razonamiento de la vuelta anterior: se reintenta sin él (%@)",
               msg.length > 300 ? [[msg substringToIndex:300] stringByAppendingString:@"…"] : msg]];
    [self sendMessages:[self messagesWithoutThinking:messages] question:question image:image round:round attempt:attempt token:token];
    return YES;
}

/// Tokens de cada vuelta: muestra si la caché está funcionando.
- (void)logUsage:(NSDictionary *)usage round:(NSInteger)round {
    if (![usage isKindOfClass:[NSDictionary class]]) return;
    NSInteger input = [usage[@"input_tokens"] integerValue];
    NSInteger read = [usage[@"cache_read_input_tokens"] integerValue];
    NSInteger written = [usage[@"cache_creation_input_tokens"] integerValue];
    NSInteger output = [usage[@"output_tokens"] integerValue];
    [self log:[NSString stringWithFormat:@"Vuelta %ld: entrada %ld tokens (caché leída %ld, guardada %ld), salida %ld, razonamiento %@",
               (long)round + 1, (long)(input + read + written), (long)read, (long)written, (long)output,
               self.noEffort ? @"normal" : (self.currentEffort ?: @"normal")]];
}

- (BOOL)isRetryable:(NSInteger)code error:(NSError *)error {
    if (error) {
        return error.code == NSURLErrorTimedOut || error.code == NSURLErrorNetworkConnectionLost ||
               error.code == NSURLErrorCannotConnectToHost || error.code == NSURLErrorDNSLookupFailed ||
               error.code == NSURLErrorNotConnectedToInternet || error.code == NSURLErrorSecureConnectionFailed;
    }
    return code == 429 || code == 500 || code == 502 || code == 503 || code == 504 || code == 529;
}

/// El prompt fijo va en caché; la memoria personal cambia, así que va en un bloque aparte después.
- (NSArray *)currentSystem {
    NSMutableArray *system = [NSMutableArray arrayWithObject:@{ @"type": @"text", @"text": [self systemPrompt],
                                                                @"cache_control": @{ @"type": @"ephemeral" } }];
    NSString *memoryBlock = [[ClaudeMemory shared] promptBlock];
    if (memoryBlock) [system addObject:@{ @"type": @"text", @"text": memoryBlock }];
    return system;
}

- (NSMutableURLRequest *)requestForMessages:(NSArray *)messages stream:(BOOL)stream {
    // Las vueltas de una misma pregunta usan el system y las herramientas del comienzo.
    return [self requestForMessages:messages stream:stream maxTokens:1500 cacheHistory:!self.noHistoryCache
                             system:self.questionSystem ?: [self currentSystem] tools:self.questionTools ?: [self tools]];
}

- (NSMutableURLRequest *)requestForMessages:(NSArray *)messages stream:(BOOL)stream maxTokens:(NSInteger)maxTokens
                              cacheHistory:(BOOL)cacheHistory system:(NSArray *)system tools:(NSArray *)tools {
    NSMutableDictionary *body = [@{ @"model": [ClaudeBridge model],
                                    @"max_tokens": @(maxTokens),
                                    @"system": system,
                                    @"tools": tools,
                                    @"messages": cacheHistory ? [self messagesWithCacheBreakpoint:messages] : messages } mutableCopy];
    if (stream) body[@"stream"] = @YES;
    if (!self.noEffort && self.currentEffort) body[@"output_config"] = @{ @"effort": self.currentEffort };
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!bodyData) return nil;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kAPIURL]];
    req.HTTPMethod = @"POST";
    // Con streaming es el tiempo máximo sin recibir nada (la API manda "ping" mientras trabaja).
    req.timeoutInterval = stream ? 60 : 90;
    [req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
    if (stream) [req setValue:@"text/event-stream" forHTTPHeaderField:@"accept"];
    [req setValue:@"2023-06-01" forHTTPHeaderField:@"anthropic-version"];
    [req setValue:[ClaudeBridge apiKey] ?: @"" forHTTPHeaderField:@"x-api-key"];
    req.HTTPBody = bodyData;
    return req;
}

/// Mientras la persona habla: abre la conexión con la API y deja lista la caché del prompt, para
/// que la pregunta salga "en caliente". Pide 0 tokens (no genera respuesta); cuesta muy poco.
/// Solo si pasó más de un minuto desde la última llamada (si no, ya está todo caliente).
- (void)prewarmForImage:(BOOL)withImage {
    if (![ClaudeBridge apiKey]) return;
    if (self.lastApiCallAt && [[NSDate date] timeIntervalSinceDate:self.lastApiCallAt] < 60) return;
    self.lastApiCallAt = [NSDate date];
    // El mismo nivel de razonamiento que tendrá la pregunta (es parte de lo que se guarda en caché).
    self.currentEffort = withImage ? @"medium" : @"low";
    NSArray *messages = @[ @{ @"role": @"user", @"content": @"warmup" } ];
    NSMutableURLRequest *req = [self requestForMessages:messages stream:NO maxTokens:0 cacheHistory:NO
                                                 system:[self currentSystem] tools:[self tools]];
    if (!req) return;
    req.timeoutInterval = 20;
    NSDate *start = [NSDate date];
    [[[ClaudeStream sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *usage = [json isKindOfClass:[NSDictionary class]] ? json[@"usage"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || code != 200) {
                [self log:[NSString stringWithFormat:@"Precalentado falló (%@)", error ? error.localizedDescription : [NSString stringWithFormat:@"HTTP %ld", (long)code]]];
                return;
            }
            [self log:[NSString stringWithFormat:@"Precalentado en %.1f s (caché leída %@, guardada %@)",
                       [[NSDate date] timeIntervalSinceDate:start], usage[@"cache_read_input_tokens"] ?: @0,
                       usage[@"cache_creation_input_tokens"] ?: @0]];
        });
    }] resume];
}

/// Una vuelta de la conversación: con streaming si está activo y funcionando; si no, la llamada normal.
- (void)sendMessages:(NSArray *)messages question:(NSString *)question image:(NSData *)image round:(NSInteger)round
             attempt:(NSInteger)attempt token:(NSUInteger)token {
    self.lastApiCallAt = [NSDate date];
    if ([ClaudeBridge streamingEnabled] && !self.streamingBroken) {
        [self streamMessages:messages question:question image:image round:round attempt:attempt token:token];
    } else {
        [self postMessages:messages question:question image:image round:round attempt:attempt token:token];
    }
}

- (void)retryMessages:(NSArray *)messages question:(NSString *)question image:(NSData *)image round:(NSInteger)round
              attempt:(NSInteger)attempt token:(NSUInteger)token reason:(NSString *)reason {
    [self log:[NSString stringWithFormat:@"Reintentando (%@)", reason]];
    if (!self.streamingSpeech) [self setStatus:@"Reintentando…"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((attempt + 1) * 1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != self.requestToken) return;
        [self sendMessages:messages question:question image:image round:round attempt:attempt + 1 token:token];
    });
}

#pragma mark Con streaming

- (void)streamMessages:(NSArray *)messages question:(NSString *)question image:(NSData *)image round:(NSInteger)round
               attempt:(NSInteger)attempt token:(NSUInteger)token {
    NSMutableURLRequest *req = [self requestForMessages:messages stream:YES];
    if (!req) { self.thinking = NO; [self failWith:@"No pude preparar la pregunta."]; return; }

    ClaudeStream *stream = [[ClaudeStream alloc] initWithRequest:req];
    [self.activeStream cancel];
    self.activeStream = stream;
    __weak typeof(self) weakSelf = self;
    stream.logHandler = ^(NSString *line) { [weakSelf log:line]; };
    stream.blockStartHandler = ^(NSDictionary *block) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || token != self.requestToken) return;
        if ([block[@"type"] isEqual:@"server_tool_use"]) [self setStatus:@"Buscando en internet…"];
    };
    stream.textHandler = ^(NSString *delta) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || token != self.requestToken) return;
        if (!self.firstTextAt) self.firstTextAt = [NSDate date];
        [self.answerText appendString:delta];
        if (!self.silentAnswer) {
            [self.pendingSpeech appendString:delta];
            [self speakReadySentences:NO];
        }
    };
    stream.completion = ^(NSDictionary *message, NSInteger status, NSDictionary *errorBody, NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || token != self.requestToken) return;
        if (self.activeStream == stream) self.activeStream = nil;
        if (message) {
            [self logUsage:message[@"usage"] round:round];
            NSArray *blocks = [message[@"content"] isKindOfClass:[NSArray class]] ? message[@"content"] : @[];
            NSString *stop = [message[@"stop_reason"] isKindOfClass:[NSString class]] ? message[@"stop_reason"] : @"";
            [self handleBlocks:blocks stop:stop messages:messages question:question image:image round:round
                         token:token streamed:YES];
            return;
        }
        [self streamFailed:status body:errorBody error:error textInRound:stream.receivedText
                  messages:messages question:question image:image round:round attempt:attempt token:token];
    };
    [stream start];
}

- (void)streamFailed:(NSInteger)status body:(NSDictionary *)body error:(NSError *)error textInRound:(BOOL)textInRound
            messages:(NSArray *)messages question:(NSString *)question image:(NSData *)image round:(NSInteger)round
             attempt:(NSInteger)attempt token:(NSUInteger)token {
    BOOL streamError = [error.domain isEqualToString:ClaudeStreamErrorDomain];
    BOOL sseErrorEvent = streamError && error.code == ClaudeStreamErrorEvent;
    NSDictionary *apiError = [body[@"error"] isKindOfClass:[NSDictionary class]] ? body[@"error"] : nil;
    NSString *apiErrorType = [apiError[@"type"] isKindOfClass:[NSString class]] ? apiError[@"type"] : @"";
    NSString *reason = error ? error.localizedDescription : [NSString stringWithFormat:@"HTTP %ld", (long)status];

    if (textInRound) {
        // Ya se estaba diciendo esta parte: repetir la vuelta repetiría lo dicho. Se termina aquí.
        [self log:[NSString stringWithFormat:@"La respuesta se cortó a la mitad (%@)", reason]];
        self.thinking = NO;
        [self speakReadySentences:YES];
        [self failWith:@"Se cortó la conexión. Pregúntame de nuevo si quieres el resto."];
        return;
    }
    if (status == 400 && [self retryWithoutThinking:body messages:messages question:question image:image
                                              round:round attempt:attempt token:token]) return;
    if (status == 400 && [self recoverFromBadRequest:body]) {
        [self sendMessages:messages question:question image:image round:round attempt:attempt token:token];
        return;
    }
    if (streamError && !sseErrorEvent) {
        // El streaming en sí no funcionó (llegó algo que no se pudo leer o se cortó sin terminar):
        // repetir esta vuelta sin streaming y seguir así hasta que se reinicie la app.
        self.streamingBroken = YES;
        [self log:[NSString stringWithFormat:@"El streaming falló (%@): se usa el modo normal", reason]];
        [self postMessages:messages question:question image:image round:round attempt:attempt token:token];
        return;
    }
    BOOL retryable = sseErrorEvent
        ? ([apiErrorType isEqualToString:@"overloaded_error"] || [apiErrorType isEqualToString:@"api_error"] ||
           [apiErrorType isEqualToString:@"rate_limit_error"])
        : [self isRetryable:status error:error];
    if (attempt < 2 && retryable) {
        [self retryMessages:messages question:question image:image round:round attempt:attempt token:token
                     reason:sseErrorEvent ? apiErrorType : reason];
        return;
    }
    self.thinking = NO;
    if (error && !streamError) {
        [self log:[NSString stringWithFormat:@"Sin conexión: %@", error.localizedDescription]];
        [self failWith:@"No pude conectarme. Revisa tu internet."];
        return;
    }
    NSInteger code = status;
    if (sseErrorEvent) {
        code = [apiErrorType isEqualToString:@"overloaded_error"] ? 529
             : [apiErrorType isEqualToString:@"rate_limit_error"] ? 429 : 500;
    }
    [self handleAPIError:code json:body];
}

#pragma mark Sin streaming

- (void)postMessages:(NSArray *)messages question:(NSString *)question image:(NSData *)image round:(NSInteger)round
             attempt:(NSInteger)attempt token:(NSUInteger)token {
    NSMutableURLRequest *req = [self requestForMessages:messages stream:NO];
    if (!req) { self.thinking = NO; [self failWith:@"No pude preparar la pregunta."]; return; }

    [[[ClaudeStream sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token != self.requestToken) return;  // la pregunta se canceló mientras tanto
            NSInteger code = error ? 0 : [(NSHTTPURLResponse *)response statusCode];
            if ((error || code != 200) && attempt < 2 && [self isRetryable:code error:error]) {
                [self retryMessages:messages question:question image:image round:round attempt:attempt token:token
                             reason:error ? error.localizedDescription : [NSString stringWithFormat:@"HTTP %ld", (long)code]];
                return;
            }
            if (error) {
                [self log:[NSString stringWithFormat:@"Sin conexión: %@", error.localizedDescription]];
                self.thinking = NO;
                [self failWith:@"No pude conectarme. Revisa tu internet."];
                return;
            }
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (code == 400 && [self retryWithoutThinking:json messages:messages question:question image:image
                                                    round:round attempt:attempt token:token]) return;
            if (code == 400 && [json isKindOfClass:[NSDictionary class]] && [self recoverFromBadRequest:json]) {
                [self sendMessages:messages question:question image:image round:round attempt:attempt token:token];
                return;
            }
            if (code != 200 || ![json isKindOfClass:[NSDictionary class]]) {
                self.thinking = NO;
                [self handleAPIError:code json:json];
                return;
            }
            [self logUsage:json[@"usage"] round:round];
            NSArray *blocks = [json[@"content"] isKindOfClass:[NSArray class]] ? json[@"content"] : @[];
            NSString *stop = [json[@"stop_reason"] isKindOfClass:[NSString class]] ? json[@"stop_reason"] : @"";
            [self handleBlocks:blocks stop:stop messages:messages question:question image:image round:round
                         token:token streamed:NO];
        });
    }] resume];
}

#pragma mark Respuesta

/// Qué hacer con una respuesta completa: seguir con herramientas, continuar la búsqueda o terminar.
- (void)handleBlocks:(NSArray *)blocks stop:(NSString *)stop messages:(NSArray *)messages question:(NSString *)question
               image:(NSData *)image round:(NSInteger)round token:(NSUInteger)token streamed:(BOOL)streamed {
    if ([stop isEqualToString:@"pause_turn"] && round < kMaxRounds) {
        // Los bloques (server_tool_use, web_search_tool_result…) vuelven tal cual para que la API siga.
        NSMutableArray *next = [messages mutableCopy];
        [next addObject:@{ @"role": @"assistant", @"content": blocks }];
        [self setStatus:@"Buscando en internet…"];
        [self sendMessages:next question:question image:image round:round + 1 attempt:0 token:token];
        return;
    }

    if ([stop isEqualToString:@"tool_use"] && round < kMaxRounds) {
        // Lo que dijo antes de usar la herramienta ("Te lo anoto") se dice completo ahora.
        if (streamed && !self.silentAnswer) [self speakReadySentences:YES];
        NSMutableArray *next = [messages mutableCopy];
        [next addObject:@{ @"role": @"assistant", @"content": blocks }];
        [self runToolsIn:blocks token:token completion:^(NSArray *results) {
            if (token != self.requestToken) return;
            [next addObject:@{ @"role": @"user", @"content": results }];
            if (!self.streamingSpeech) [self setStatus:@"Pensando…"];
            [self sendMessages:next question:question image:image round:round + 1 attempt:0 token:token];
        }];
        return;
    }

    if (!streamed) {
        NSMutableString *text = [NSMutableString string];
        for (NSDictionary *block in blocks) {
            if ([block isKindOfClass:[NSDictionary class]] && [block[@"type"] isEqual:@"text"]) {
                id t = block[@"text"];
                if ([t isKindOfClass:[NSString class]]) [text appendString:t];
            }
        }
        [self.answerText appendString:text];
        // Si una vuelta anterior ya se estaba diciendo por frases, esta sigue en la misma cola.
        if (self.streamingSpeech) [self.pendingSpeech appendString:text];
    }
    if (![stop isEqualToString:@"end_turn"]) [self log:[NSString stringWithFormat:@"Respuesta terminó por %@", stop.length ? stop : @"?"]];
    [self completeAnswerForQuestion:question image:image];
}

- (void)completeAnswerForQuestion:(NSString *)question image:(NSData *)image {
    self.thinking = NO;
    if (!self.silentAnswer && self.pendingSpeech.length) [self speakReadySentences:YES];
    NSString *clean = [self cleanForSpeech:self.answerText];
    if (clean.length == 0) clean = @"Listo.";
    [self recordAnswer:clean question:question image:(image ?: self.currentImage)];  // también la foto HD de foto_hd
    NSLog(@"[ClaudeBridge] respuesta: %@", clean);
    [self logTimings];

    if (self.silentAnswer) {
        self.silentAnswer = NO;
        [self finishWithStatus:@""];
    } else if (self.streamingSpeech) {
        self.followUpAfterSpeech = [ClaudeBridge continueListening];
        [self setStatus:@"Hablando…"];
        [self closeStreamSpeech];
    } else {
        [self speak:clean thenListen:NO followUp:[ClaudeBridge continueListening]];
    }
}

/// Una línea con el tiempo de cada etapa, para saber dónde se va el tiempo.
- (void)logTimings {
    if (!self.questionSentAt) return;
    NSDate *sent = self.questionSentAt;
    NSString *(^since)(NSDate *) = ^NSString *(NSDate *d) {
        return d ? [NSString stringWithFormat:@"%.1f s", [d timeIntervalSinceDate:sent]] : @"—";
    };
    [self log:[NSString stringWithFormat:@"Tiempos: escuchar %.1f s (incluye %.1f s de silencio final) · primer texto de Claude %@ · primera frase %@ · respuesta completa %@ (%lu frases)",
               self.listenDuration, self.lastSilence ?: kSilenceAfterTalk, since(self.firstTextAt), since(self.firstSentenceAt),
               since([NSDate date]), (unsigned long)self.streamSentences]];
}

/// Guarda la pregunta y la respuesta en el contexto de la conversación y en el historial.
- (void)recordAnswer:(NSString *)answer question:(NSString *)question image:(NSData *)image {
    // Sin foto, se guarda el texto tal como se envió: así la próxima pregunta reutiliza la caché.
    id historyQuestion = image ? [NSString stringWithFormat:@"%@ (con una foto de los lentes)", question]
        : (self.currentSentText ? @[ @{ @"type": @"text", @"text": self.currentSentText } ] : question);
    NSString *historyAnswer = answer;
    if (self.actionsThisTurn.count) {
        historyAnswer = [NSString stringWithFormat:@"%@ [Acciones realizadas: %@]", answer, [self.actionsThisTurn componentsJoinedByString:@"; "]];
    }
    [self.history addObject:@{ @"role": @"user", @"content": historyQuestion }];
    [self.history addObject:@{ @"role": @"assistant", @"content": historyAnswer }];
    while (self.history.count > kMaxHistory) [self.history removeObjectsInRange:NSMakeRange(0, 2)];

    [self addEntryQuestion:question answer:answer image:image actions:self.actionsThisTurn];
    self.currentSentText = nil;
    self.currentQuestion = nil;
    self.currentImage = nil;
}

/// Si la respuesta se cortó a la mitad, guardar lo que alcanzó a llegar.
- (void)recordPartialAnswer:(NSString *)note {
    if (!self.currentQuestion) return;
    NSString *clean = [self cleanForSpeech:self.answerText];
    if (clean.length == 0) return;
    [self recordAnswer:[NSString stringWithFormat:@"%@ (%@)", clean, note] question:self.currentQuestion image:self.currentImage];
}

#pragma mark Frases

static BOOL ClaudeCharIn(unichar c, NSString *set) {
    return [set rangeOfString:[NSString stringWithCharacters:&c length:1]].location != NSNotFound;
}

/// ¿El punto en la posición i cierra una abreviatura ("Sr.", "Av.", una inicial) y no una frase?
- (BOOL)isAbbreviationAt:(NSUInteger)i inText:(NSString *)s from:(NSUInteger)start {
    if ([s characterAtIndex:i] != '.') return NO;
    NSUInteger b = i;
    while (b > start && [[NSCharacterSet letterCharacterSet] characterIsMember:[s characterAtIndex:b - 1]]) b--;
    if (b == i) return NO;
    NSString *word = [s substringWithRange:NSMakeRange(b, i - b)];
    if (word.length == 1 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[word characterAtIndex:0]]) return YES;
    static NSSet *abbrev;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        abbrev = [NSSet setWithArray:@[@"sr", @"sra", @"srta", @"dr", @"dra", @"av", @"avda", @"ud", @"uds", @"aprox",
                                       @"prof", @"ing", @"lic", @"núm", @"nro", @"n", @"no", @"pág", @"ej", @"vs", @"cía", @"depto", @"st"]];
    });
    return [abbrev containsObject:word.lowercaseString];
}

/// Saca de pendingSpeech las frases completas. Una frase termina en . ! ? … seguido de un
/// espacio (o en un salto de línea). Con all, también lo que quede al final.
- (NSArray<NSString *> *)takeSentences:(BOOL)all {
    NSString *s = [self.pendingSpeech copy];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSUInteger start = 0, len = s.length;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [s characterAtIndex:i];
        NSUInteger cut = NSNotFound;
        if (c == '\n') {
            cut = i + 1;
        } else if (ClaudeCharIn(c, @".!?…")) {
            NSUInteger j = i + 1;
            while (j < len && ClaudeCharIn([s characterAtIndex:j], @"\"'»”’)]")) j++;
            // Si el texto termina justo en el punto, todavía no se sabe si sigue (por ejemplo "3." antes de "5").
            if (j < len && [ws characterIsMember:[s characterAtIndex:j]] && ![self isAbbreviationAt:i inText:s from:start]) cut = j;
        }
        if (cut == NSNotFound) continue;
        NSString *piece = [[s substringWithRange:NSMakeRange(start, cut - start)] stringByTrimmingCharactersInSet:ws];
        if (piece.length >= 3 || c == '\n') {
            if (piece.length) [out addObject:piece];
            start = cut;
        }
    }
    if (all && start < len) {
        NSString *rest = [[s substringFromIndex:start] stringByTrimmingCharactersInSet:ws];
        if (rest.length) [out addObject:rest];
        start = len;
    }
    [self.pendingSpeech deleteCharactersInRange:NSMakeRange(0, start)];
    return out;
}

- (void)speakReadySentences:(BOOL)all {
    if (self.silentAnswer) { [self.pendingSpeech setString:@""]; return; }
    for (NSString *sentence in [self takeSentences:all]) {
        NSString *clean = [self cleanForSpeech:sentence];
        if (clean.length) [self enqueueSentence:clean];
    }
}

/// Ejecuta en orden las herramientas del iPhone que pidió Claude.
- (void)runToolsIn:(NSArray *)blocks token:(NSUInteger)token completion:(void (^)(NSArray *results))completion {
    NSMutableArray *calls = [NSMutableArray array];
    for (NSDictionary *b in blocks) {
        if ([b isKindOfClass:[NSDictionary class]] && [b[@"type"] isEqual:@"tool_use"]) [calls addObject:b];
    }
    [self runToolCalls:calls index:0 results:[NSMutableArray array] token:token completion:completion];
}

- (void)runToolCalls:(NSArray *)calls index:(NSUInteger)i results:(NSMutableArray *)results token:(NSUInteger)token
          completion:(void (^)(NSArray *results))completion {
    // Si la pregunta se cortó (botón, Detener, pregunta nueva), no seguir con las demás herramientas.
    if (token != self.requestToken) return;
    if (i >= calls.count) { completion(results); return; }
    NSDictionary *call = calls[i];
    NSString *name = [call[@"name"] isKindOfClass:[NSString class]] ? call[@"name"] : @"";
    NSDictionary *input = [call[@"input"] isKindOfClass:[NSDictionary class]] ? call[@"input"] : @{};
    NSString *toolId = [call[@"id"] isKindOfClass:[NSString class]] ? call[@"id"] : @"";
    [self setStatus:[[ClaudeTools shared] statusForTool:name]];
    __block BOOL answered = NO;
    void (^finish)(NSString *, BOOL) = ^(NSString *result, BOOL isError) {
        if (answered) return;  // ya respondió el seguro de tiempo (o al revés)
        answered = YES;
        NSLog(@"[ClaudeBridge] herramienta %@ -> %@", name, result);
        NSString *brief = result.length > 180 ? [[result substringToIndex:180] stringByAppendingString:@"…"] : result;
        [self log:[NSString stringWithFormat:@"Herramienta %@%@: %@", name, isError ? @" (error)" : @"",
                   [brief stringByReplacingOccurrencesOfString:@"\n" withString:@" "]]];
        // La foto HD va a la IA dentro del resultado de la herramienta (imagen + texto).
        NSData *image = nil;
        if ([name isEqualToString:@"foto_hd"]) {
            image = [ClaudeTools shared].pendingToolImage;
            [ClaudeTools shared].pendingToolImage = nil;
        }
        if (!isError && !image) [self.actionsThisTurn addObject:result];
        id content = result.length ? result : @"(sin resultado)";
        if (image) {
            content = @[ @{ @"type": @"image", @"source": @{ @"type": @"base64", @"media_type": [self mediaTypeForImage:image],
                                                              @"data": [image base64EncodedStringWithOptions:0] } },
                         @{ @"type": @"text", @"text": content } ];
            self.currentImage = image;   // queda guardada junto a la respuesta en el historial
        }
        [results addObject:@{ @"type": @"tool_result",
                              @"tool_use_id": toolId,
                              @"content": content,
                              @"is_error": @(isError) }];
        [self runToolCalls:calls index:i + 1 results:results token:token completion:completion];
    };
    // Seguro: si una herramienta no contesta (permiso sin responder, Mapas o ubicación trabados),
    // la respuesta sigue igual en vez de quedarse "trabajando" para siempre.
    NSTimeInterval limit = [name isEqualToString:@"foto_hd"] ? 100 : 25;  // la foto HD usa el Wi-Fi: tarda más
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (answered) return;
        finish(@"La herramienta no respondió a tiempo. Dile a la persona que no se pudo completar y que lo intente de nuevo.", YES);
    });
    [[ClaudeTools shared] runTool:name input:input completion:finish];
}

- (void)handleAPIError:(NSInteger)code json:(NSDictionary *)json {
    NSString *msg = nil;
    if ([json isKindOfClass:[NSDictionary class]] && [json[@"error"] isKindOfClass:[NSDictionary class]]) {
        id m = json[@"error"][@"message"];
        if ([m isKindOfClass:[NSString class]]) msg = m;
    }
    NSLog(@"[ClaudeBridge] HTTP %ld: %@", (long)code, msg);
    [self log:[NSString stringWithFormat:@"Error %ld de la API: %@", (long)code, msg.length > 500 ? [[msg substringToIndex:500] stringByAppendingString:@"…"] : (msg ?: @"(sin detalle)")]];
    if (code == 400 && self.history.count) {
        // Si el contexto guardado quedó inválido, todas las preguntas siguientes fallarían igual.
        [self.history removeAllObjects];
        [self log:@"Se borró el contexto de la conversación para que la próxima pregunta funcione"];
    }
    NSString *spoken;
    if (code == 401) spoken = @"La clave de la API no es válida.";
    else if (code == 400 && msg && [msg rangeOfString:@"credit" options:NSCaseInsensitiveSearch].location != NSNotFound)
        spoken = @"Tu cuenta de la API no tiene saldo.";
    else if (code == 400 && msg && [msg rangeOfString:@"web search" options:NSCaseInsensitiveSearch].location != NSNotFound)
        spoken = @"La búsqueda web está desactivada en tu cuenta de la API.";
    else if (code == 404) spoken = @"El modelo configurado no existe. Revisa el nombre del modelo.";
    else if (code == 429 || code == 529) spoken = @"El servicio está saturado. Intenta de nuevo en un momento.";
    else spoken = [NSString stringWithFormat:@"Error %ld de la API.", (long)code];
    [self setStatus:[NSString stringWithFormat:@"Error %ld: %@", (long)code, msg ?: @""]];
    [self failWith:spoken];
}

- (NSString *)cleanForSpeech:(NSString *)text {
    NSString *t = text;
    for (NSString *s in @[@"**", @"__", @"`", @"#"]) t = [t stringByReplacingOccurrencesOfString:s withString:@""];
    NSRegularExpression *url = [NSRegularExpression regularExpressionWithPattern:@"https?://\\S+" options:0 error:nil];
    t = [url stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@""];
    return [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

#pragma mark - Voz

+ (NSArray<AVSpeechSynthesisVoice *> *)spanishVoices {
    NSArray *regions = @[@"es-CL", @"es-MX", @"es-US", @"es-ES"];
    NSMutableArray *list = [NSMutableArray array];
    for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
        if ([v.language hasPrefix:@"es"]) [list addObject:v];
    }
    [list sortUsingComparator:^NSComparisonResult(AVSpeechSynthesisVoice *a, AVSpeechSynthesisVoice *b) {
        BOOL fa = a.gender == AVSpeechSynthesisVoiceGenderFemale, fb = b.gender == AVSpeechSynthesisVoiceGenderFemale;
        if (fa != fb) return fa ? NSOrderedAscending : NSOrderedDescending;
        if (a.quality != b.quality) return a.quality > b.quality ? NSOrderedAscending : NSOrderedDescending;
        NSUInteger ra = [regions indexOfObject:a.language], rb = [regions indexOfObject:b.language];
        if (ra != rb) return ra < rb ? NSOrderedAscending : NSOrderedDescending;
        return [a.name compare:b.name];
    }];
    return list;
}

+ (NSString *)voiceIdentifier {
    NSString *v = [[NSUserDefaults standardUserDefaults] stringForKey:kVoiceKey];
    return v.length ? v : nil;
}

+ (void)setVoiceIdentifier:(NSString *)identifier {
    if (identifier.length) [[NSUserDefaults standardUserDefaults] setObject:identifier forKey:kVoiceKey];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:kVoiceKey];
}

+ (AVSpeechSynthesisVoice *)selectedVoice {
    NSString *saved = [self voiceIdentifier];
    if (saved) {
        AVSpeechSynthesisVoice *v = [AVSpeechSynthesisVoice voiceWithIdentifier:saved];
        if (v) return v;
    }
    AVSpeechSynthesisVoice *best = [self spanishVoices].firstObject;
    return best ?: [AVSpeechSynthesisVoice voiceWithLanguage:@"es-MX"];
}

+ (NSString *)currentVoiceName {
    AVSpeechSynthesisVoice *v = [self selectedVoice];
    NSString *q = v.quality == AVSpeechSynthesisVoiceQualityPremium ? @" (premium)"
                : v.quality == AVSpeechSynthesisVoiceQualityEnhanced ? @" (mejorada)" : @"";
    return [NSString stringWithFormat:@"%@%@", v.name ?: @"Automática", q];
}

- (AVSpeechSynthesisVoice *)spanishVoice {
    return [ClaudeBridge selectedVoice];
}

- (void)previewVoice {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.busy) return;
        self.busy = YES;
        [self speak:@"Hola, así voy a sonar en tus lentes. ¿Se entiende bien?" thenListen:NO followUp:NO];
    });
}

- (AVSpeechUtterance *)utteranceFor:(NSString *)text {
    AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
    u.voice = [self spanishVoice];
    float rate = AVSpeechUtteranceDefaultSpeechRate * [LensSpeechPlayer speechRateFactor];
    u.rate = MAX(AVSpeechUtteranceMinimumSpeechRate, MIN(AVSpeechUtteranceMaximumSpeechRate, rate));
    u.volume = 1.0;
    return u;
}

/// Calla la voz (optimizada y normal) sin tocar la pregunta en curso.
- (void)haltVoice {
    self.speechToken++;
    [self stopCue];
    self.talking = NO;
    [self.speechWatchdog invalidate]; self.speechWatchdog = nil;
    [[LensSpeechPlayer shared] stop];
    if (self.synth.isSpeaking) [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
}

- (void)stopTalking {
    if (self.streamingSpeech) {
        // Se corta una respuesta que todavía está llegando: también se descarta el resto.
        self.streamingSpeech = NO;
        [self.plainQueue removeAllObjects];
        if (self.thinking) {
            self.requestToken++;
            [self.activeStream cancel];
            self.activeStream = nil;
            self.thinking = NO;
            [self log:@"Respuesta interrumpida mientras llegaba"];
            [self recordPartialAnswer:@"respuesta interrumpida"];
        }
    }
    [self haltVoice];
}

#pragma mark Voz por frases (streaming)

/// Empieza a decir la respuesta con la primera frase lista. La sesión de audio se
/// configura una vez y las frases siguientes se encolan sin cortes.
- (void)beginStreamSpeech {
    [self haltVoice];
    [self configureAudioSessionForSpeaking];  // si falla, ya probó el respaldo y lo anotó
    self.listenAfterSpeech = NO;
    self.followUpAfterSpeech = NO;
    self.streamingSpeech = YES;
    self.streamSpeechClosed = NO;
    self.streamPlainVoice = ![LensSpeechPlayer enhancedVoice];
    self.streamPlainStarted = NO;
    self.streamMuted = NO;
    self.streamSentences = 0;
    [self.plainQueue removeAllObjects];
    self.talking = YES;
    [self setStatus:@"Hablando…"];
    self.firstSentenceAt = [NSDate date];
    // Pausa inicial: da tiempo a que el Bluetooth cambie de perfil sin cortar la primera palabra.
    self.streamLeadIn = [ClaudeBridge noProfileSwitch] ? 0.12 : 0.35;
    if (self.streamPlainVoice) return;

    NSUInteger t = self.speechToken;
    [[LensSpeechPlayer shared] beginQueueWithLeadIn:self.streamLeadIn completion:^(BOOL ok, NSArray<AVSpeechUtterance *> *unspoken) {
        if (t != self.speechToken || !self.streamingSpeech) return;
        if (ok) { [self streamSpeechFinished]; return; }
        [self log:[NSString stringWithFormat:@"Voz optimizada no disponible en este momento: se usa la normal (%lu frases pendientes)",
                   (unsigned long)unspoken.count]];
        self.streamPlainVoice = YES;
        for (AVSpeechUtterance *u in unspoken) [self speakPlainQueued:u.speechString];
        [self checkPlainStreamDone];
    }];
}

- (void)enqueueSentence:(NSString *)sentence {
    if (self.silentAnswer) return;
    if (!self.streamingSpeech) [self beginStreamSpeech];
    if (self.streamSpeechClosed) return;
    self.streamSentences++;
    if (self.streamMuted) return;
    if (self.streamPlainVoice) [self speakPlainQueued:sentence];
    else [[LensSpeechPlayer shared] enqueue:[self utteranceFor:sentence]];
}

/// No vendrán más frases: al terminar de sonar sigue speechEnded (escuchar de nuevo, etc.).
- (void)closeStreamSpeech {
    if (!self.streamingSpeech) return;
    self.streamSpeechClosed = YES;
    // Seguro: si la voz no avisa que terminó (audio trabado), no quedarse "hablando" para siempre.
    // Unos 0,1 s por letra de toda la respuesta, más margen: siempre más de lo que tarda en decirse.
    NSUInteger t = self.speechToken;
    NSTimeInterval limit = 20.0 + 0.1 * (self.answerText.length + 120);
    __weak typeof(self) weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:limit repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.speechToken || !self.streamingSpeech) return;
        [self log:@"La voz se quedó trabada al responder: se cierra"];
        [self stopTalking];
        [self finishWithStatus:@""];
    }];
    if (self.streamPlainVoice || self.streamMuted) [self checkPlainStreamDone];
    else [[LensSpeechPlayer shared] finishQueue];
}

/// Voz normal: AVSpeechSynthesizer ya encola las frases por sí mismo.
- (void)speakPlainQueued:(NSString *)text {
    AVSpeechUtterance *u = [self utteranceFor:text];
    BOOL first = !self.streamPlainStarted;
    if (first) { u.preUtteranceDelay = self.streamLeadIn; self.streamPlainStarted = YES; }
    [self.plainQueue addObject:u];
    [self.synth speakUtterance:u];
    if (!first) return;
    // Si la voz no arranca (audio ocupado, sesión rechazada), no quedarse esperando para siempre.
    NSUInteger t = self.speechToken;
    __weak typeof(self) weakSelf = self;
    [self.speechWatchdog invalidate];
    self.speechWatchdog = [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.speechToken || !self.streamingSpeech || self.synth.isSpeaking) return;
        [self log:@"La voz no arrancó"];
        self.streamMuted = YES;
        [self.plainQueue removeAllObjects];
        [self checkPlainStreamDone];
    }];
}

- (void)checkPlainStreamDone {
    if (self.streamingSpeech && self.streamSpeechClosed && self.plainQueue.count == 0) [self streamSpeechFinished];
}

- (void)streamSpeechFinished {
    if (!self.streamingSpeech) return;
    self.streamingSpeech = NO;
    [self.plainQueue removeAllObjects];
    [self speechEnded];
}

- (void)speak:(NSString *)text thenListen:(BOOL)listen followUp:(BOOL)followUp {
    [self stopTalking];
    // Con la voz por datos no se usa el micrófono: la sesión queda en calidad de música.
    if (listen && ![self listenByData]) [self configureAudioSessionForListening];
    else [self configureAudioSessionForSpeaking];  // si falla, ya probó el respaldo y lo anotó
    self.listenAfterSpeech = listen;
    self.followUpAfterSpeech = followUp;
    [self setStatus:listen ? @"…" : @"Hablando…"];

    NSUInteger t = self.speechToken;
    self.talking = YES;
    // Pausa inicial: da tiempo a que el Bluetooth cambie de perfil sin cortar la primera palabra.
    NSTimeInterval leadIn = [ClaudeBridge noProfileSwitch] ? 0.12 : 0.35;
    if ([LensSpeechPlayer enhancedVoice]) {
        [[LensSpeechPlayer shared] speak:[self utteranceFor:text] leadIn:leadIn completion:^(BOOL played) {
            if (t != self.speechToken) return;
            if (played) { [self speechEnded]; return; }
            [self log:@"Voz optimizada no disponible en este momento: se usa la normal"];
            [self speakPlain:text token:t leadIn:leadIn];
        }];
    } else {
        [self speakPlain:text token:t leadIn:leadIn];
    }
    // Seguro: si la voz nunca avisa que terminó (audio trabado), no quedarse "hablando" para
    // siempre. Unos 0,1 s por letra más margen: siempre más de lo que tarda en decirse.
    NSTimeInterval limit = 15.0 + 0.1 * text.length;
    __weak typeof(self) weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:limit repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.speechToken || !self.talking) return;
        [self log:@"La voz se quedó trabada: se sigue sin esperarla"];
        [[LensSpeechPlayer shared] stop];
        if (self.synth.isSpeaking) [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        [self speechEnded];
    }];
}

- (void)speakPlain:(NSString *)text token:(NSUInteger)t leadIn:(NSTimeInterval)leadIn {
    AVSpeechUtterance *u = [self utteranceFor:text];
    u.preUtteranceDelay = leadIn;
    self.currentUtterance = u;
    [self.synth speakUtterance:u];
    // Si la voz no arranca (audio ocupado, sesión rechazada), no quedarse esperando para siempre.
    __weak typeof(self) weakSelf = self;
    [self.speechWatchdog invalidate];
    self.speechWatchdog = [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.speechToken || self.synth.isSpeaking) return;
        [self log:@"La voz no arrancó"];
        [self speechEnded];
    }];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didStartSpeechUtterance:(AVSpeechUtterance *)utterance {
    if (utterance == self.currentUtterance ||
        (self.streamingSpeech && [self.plainQueue indexOfObjectIdenticalTo:utterance] != NSNotFound)) {
        [self.speechWatchdog invalidate]; self.speechWatchdog = nil;
    }
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
    if (self.streamingSpeech) {
        NSUInteger i = [self.plainQueue indexOfObjectIdenticalTo:utterance];
        if (i == NSNotFound) return;
        [self.plainQueue removeObjectAtIndex:i];
        [self checkPlainStreamDone];
        return;
    }
    if (utterance != self.currentUtterance || !self.talking) return;
    [self speechEnded];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    // Interrumpida: quien la interrumpió decide qué sigue.
}

/// Terminó de hablar: decidir qué sigue (escuchar, usar una foto en espera, seguir conversando o terminar).
- (void)speechEnded {
    self.streamingSpeech = NO;
    [self.speechWatchdog invalidate]; self.speechWatchdog = nil;
    self.currentUtterance = nil;
    self.talking = NO;
    self.speechToken++;
    if (self.listenAfterSpeech) {
        self.listenAfterSpeech = NO;
        [self startListeningFollowUp:NO];
    } else if (self.queuedImage) {
        NSData *next = self.queuedImage;
        self.queuedImage = nil;
        self.followUpAfterSpeech = NO;
        [self beginQuestionWithImage:next];
    } else if (self.followUpAfterSpeech) {
        self.followUpAfterSpeech = NO;
        // Pausa corta para que el Bluetooth vuelva al perfil manos libres.
        NSTimeInterval gap = [ClaudeBridge noProfileSwitch] ? 0.15 : 0.6;
        NSUInteger flow = self.flowToken;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gap * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // Si mientras tanto empezó otra pregunta (botón, foto, texto), esta escucha ya no corresponde.
            if (flow != self.flowToken) return;
            if (self.busy && !self.listening && !self.talking && !self.thinking) [self startListeningFollowUp:YES];
        });
    } else {
        [self finishWithStatus:@""];
    }
}

#pragma mark - Interrupciones y cambios de ruta

- (void)audioInterrupted:(NSNotification *)note {
    NSInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] integerValue];
    if (type != AVAudioSessionInterruptionTypeBegan) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        // Si está pensando (y todavía no habla), la respuesta sigue llegando.
        if (!self.busy || (self.thinking && !self.talking)) return;
        [self log:@"Audio interrumpido (llamada, Siri u otra app)"];
        if (self.listening) { self.pendingImage = nil; [self cancelListening]; }
        self.listenAfterSpeech = NO;
        self.followUpAfterSpeech = NO;
        [self stopTalking];
        [self finishWithStatus:@"Interrumpido"];
    });
}

- (void)inputEngineChanged:(NSNotification *)note {
    if (note.object != self.engine) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.listening || self.listeningByData) return;
        if (self.transcript.length) {
            // Ya habías hablado: enviar lo que se alcanzó a escuchar.
            [self finishListening];
        } else if (self.listenRestarts < 2) {
            self.listenRestarts++;
            [self log:@"Cambió la ruta de audio: se reabre el micrófono"];
            BOOL followUp = self.isFollowUp;
            [self cancelListening];
            NSUInteger flow = self.flowToken;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (flow == self.flowToken && self.busy && !self.listening && !self.talking && !self.thinking) {
                    [self startListeningFollowUp:followUp];
                }
            });
        }
    });
}

#pragma mark - Estado

- (void)finishWithStatus:(NSString *)status {
    self.flowToken++;
    if (self.streamingSpeech) [self stopTalking];
    if (self.listening) [self cancelListening];  // no dejar el micrófono (o la voz por datos) abierto
    [self cancelPhotoWait];
    // Nada de lo pendiente debe aparecer en la próxima conversación (antes una foto guardada
    // podía usarse mucho después, en vez de seguir conversando).
    self.pendingImage = nil;
    self.queuedImage = nil;
    self.listenAfterSpeech = NO;
    self.followUpAfterSpeech = NO;
    self.currentQuestion = nil;
    self.currentImage = nil;
    self.silentAnswer = NO;
    self.thinking = NO;
    self.busy = NO;
    self.listening = NO;
    self.expectingImage = NO;
    self.waitingForImage = NO;
    [self.waitTimer invalidate]; self.waitTimer = nil;
    [self deactivateAudioSession];
    [self setStatus:status];
    [self endBackgroundTask];
}

- (void)setStatus:(NSString *)status {
    dispatch_block_t post = ^{
        self.lastStatus = status ?: @"";
        if (self.statusHandler) self.statusHandler(self.lastStatus);
        [[NSNotificationCenter defaultCenter] postNotificationName:ClaudeBridgeStatusNotification
                                                            object:self
                                                          userInfo:@{ @"status": self.lastStatus }];
    };
    if ([NSThread isMainThread]) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

- (void)beginBackgroundTask {
    if (self.bgTask != UIBackgroundTaskInvalid) return;
    __weak typeof(self) weakSelf = self;
    self.bgTask = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"ClaudeBridge" expirationHandler:^{
        [weakSelf endBackgroundTask];
    }];
}

- (void)endBackgroundTask {
    if (self.bgTask == UIBackgroundTaskInvalid) return;
    [[UIApplication sharedApplication] endBackgroundTask:self.bgTask];
    self.bgTask = UIBackgroundTaskInvalid;
}

@end
