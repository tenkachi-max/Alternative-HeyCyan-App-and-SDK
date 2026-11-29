//
//  ClaudeBridge.m
//  QCSDKDemo
//

#import "ClaudeBridge.h"
#import "ClaudeTools.h"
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
static NSString * const kDefaultModel      = @"claude-sonnet-5-5";
static NSString * const kAPIURL            = @"https://api.anthropic.com/v1/messages";

static const NSTimeInterval kNoSpeechTimeout  = 6.0;   // primera pregunta: si no dices nada
static const NSTimeInterval kFollowUpTimeout  = 4.5;   // seguir conversando: espera más corta
static const NSTimeInterval kSilenceAfterTalk = 1.6;   // pausa que cierra la pregunta
static const NSTimeInterval kMaxListen        = 20.0;  // tope de grabación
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
        [self loadEntries];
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
    NSMutableDictionary *e = [@{ @"fecha": [NSDate date],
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
        if (self.listening || self.listenAfterSpeech || self.waitingForImage) return; // la foto se sumará sola
        if (self.synth.isSpeaking) {
            // Estaba respondiendo: cortar y escuchar la pregunta sobre la nueva foto.
            self.followUpAfterSpeech = NO;
            [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
            [self beginQuestionWithImage:nil];
        }
        // Si está pensando, expectingImage queda activo y la foto se usará en la siguiente pregunta.
    });
}

- (void)askWithoutImage {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.suspended) return;
        [self startQuestionWithImage:nil];
    });
}

- (void)askText:(NSString *)text image:(NSData *)image speak:(BOOL)speak {
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL thinking = self.busy && !self.listening && !self.listenAfterSpeech && !self.waitingForImage && !self.synth.isSpeaking;
        if (thinking) {
            [self setStatus:@"Espera a que termine la respuesta anterior…"];
            return;
        }
        if (self.listening) { self.pendingImage = nil; [self cancelListening]; }
        self.listenAfterSpeech = NO;
        self.followUpAfterSpeech = NO;
        self.waitingForImage = NO;
        [self.waitTimer invalidate]; self.waitTimer = nil;
        if (self.synth.isSpeaking) [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];

        self.busy = YES;
        self.silentAnswer = !speak;
        [self beginBackgroundTask];
        if ([ClaudeBridge apiKey] == nil) {
            [self failWith:@"Falta configurar la clave de la API en Ajustes."];
            return;
        }
        NSString *clean = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (clean.length == 0) clean = image ? @"¿Qué ves en esta foto?" : @"Hola";
        [self askClaude:clean image:image];
    });
}

/// Termina con un error: lo dice en voz alta o, si la pregunta fue escrita, lo deja como estado.
- (void)failWith:(NSString *)message {
    if (self.silentAnswer) {
        self.silentAnswer = NO;
        [self finishWithStatus:message];
    } else {
        [self speak:message thenListen:NO followUp:NO];
    }
}

- (void)stop {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.listening) {
            self.pendingImage = nil;
            self.transcript = @"";
            [self cancelListening];
        }
        self.listenAfterSpeech = NO;
        self.followUpAfterSpeech = NO;
        self.queuedImage = nil;
        if (self.synth.isSpeaking) [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        [self finishWithStatus:@""];
    });
}

- (void)startQuestionWithImage:(NSData *)imageData {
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
        if (self.synth.isSpeaking && !self.listenAfterSpeech) {
            // Interrumpe la respuesta en curso y empieza una pregunta nueva.
            self.followUpAfterSpeech = NO;
            [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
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
    self.busy = YES;
    self.pendingImage = imageData;
    [self beginBackgroundTask];

    if ([ClaudeBridge apiKey] == nil) {
        [self speak:@"Falta configurar la clave de la API en la pestaña Configuración de la app." thenListen:NO followUp:NO];
        return;
    }

    [self requestPermissions:^(BOOL granted) {
        if (!granted) {
            [self speak:@"Necesito permiso de micrófono y de reconocimiento de voz. Revísalo en Ajustes." thenListen:NO followUp:NO];
            return;
        }
        [self speak:@"Te escucho" thenListen:YES followUp:NO];
    }];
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

/// Para hablar la respuesta: perfil de música (A2DP), suena mejor que el de llamada.
- (BOOL)configureAudioSessionForSpeaking {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeSpokenAudio options:0 error:&error]) {
        NSLog(@"[ClaudeBridge] setCategory(playback) error: %@", error);
        return NO;
    }
    return [session setActive:YES error:&error];
}

/// Para escuchar: perfil manos libres (HFP), usa el micrófono de los lentes.
- (BOOL)configureAudioSessionForListening {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    AVAudioSessionCategoryOptions opts = AVAudioSessionCategoryOptionAllowBluetooth |
                                         AVAudioSessionCategoryOptionDefaultToSpeaker;
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault options:opts error:&error]) {
        NSLog(@"[ClaudeBridge] setCategory error: %@", error);
        return NO;
    }
    if (![session setActive:YES error:&error]) {
        NSLog(@"[ClaudeBridge] setActive error: %@", error);
        return NO;
    }
    for (AVAudioSessionPortDescription *port in session.availableInputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBluetoothHFP]) {
            [session setPreferredInput:port error:nil];
            break;
        }
    }
    return YES;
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
    if (![self configureAudioSessionForListening]) {
        [self finishWithStatus:@"Error de audio"];
        return;
    }

    self.isFollowUp = followUp;
    self.transcript = @"";
    SFSpeechAudioBufferRecognitionRequest *req = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    req.shouldReportPartialResults = YES;
    if (self.recognizer.supportsOnDeviceRecognition) req.requiresOnDeviceRecognition = YES;
    self.request = req;

    // Motor nuevo en cada pregunta: evita formatos de audio viejos si cambió la ruta Bluetooth.
    self.engine = [[AVAudioEngine alloc] init];
    AVAudioInputNode *input = self.engine.inputNode;
    AVAudioFormat *format = [input outputFormatForBus:0];
    if (format.sampleRate <= 0 || format.channelCount == 0) {
        [self speak:@"No pude abrir el micrófono." thenListen:NO followUp:NO];
        return;
    }
    [input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
        [req appendAudioPCMBuffer:buffer];
    }];
    [self.engine prepare];
    NSError *error = nil;
    if (![self.engine startAndReturnError:&error]) {
        NSLog(@"[ClaudeBridge] engine start error: %@", error);
        [input removeTapOnBus:0];
        [self speak:@"No pude abrir el micrófono." thenListen:NO followUp:NO];
        return;
    }

    self.listening = YES;
    [self setStatus:followUp ? @"¿Algo más? Te escucho…" : @"Escuchando…"];

    __weak typeof(self) weakSelf = self;
    self.task = [self.recognizer recognitionTaskWithRequest:req resultHandler:^(SFSpeechRecognitionResult *result, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || !self.listening) return;
            if (result) {
                self.transcript = result.bestTranscription.formattedString ?: @"";
                [self restartSilenceTimer:kSilenceAfterTalk];
                if (result.isFinal) { [self finishListening]; return; }
            }
            if (err) [self finishListening];
        });
    }];

    [self restartSilenceTimer:followUp ? kFollowUpTimeout : kNoSpeechTimeout];
    self.maxTimer = [NSTimer scheduledTimerWithTimeInterval:kMaxListen repeats:NO block:^(NSTimer *t) {
        [weakSelf finishListening];
    }];
}

- (void)restartSilenceTimer:(NSTimeInterval)interval {
    [self.silenceTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.silenceTimer = [NSTimer scheduledTimerWithTimeInterval:interval repeats:NO block:^(NSTimer *t) {
        [weakSelf finishListening];
    }];
}

/// Detiene el micrófono sin enviar nada.
- (void)cancelListening {
    self.listening = NO;
    [self.silenceTimer invalidate]; self.silenceTimer = nil;
    [self.maxTimer invalidate];     self.maxTimer = nil;
    if (self.engine.isRunning) [self.engine stop];
    [self.engine.inputNode removeTapOnBus:0];
    [self.request endAudio];
    [self.task cancel];
    self.task = nil;
    self.request = nil;
}

- (void)finishListening {
    if (!self.listening) return;
    BOOL followUp = self.isFollowUp;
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
    if (!image && self.expectingImage) {
        // La foto sigue transfiriéndose: esperarla un momento antes de enviar.
        self.waitingForImage = YES;
        self.waitingQuestion = question;
        [self setStatus:@"Esperando la foto de los lentes…"];
        __weak typeof(self) weakSelf = self;
        self.waitTimer = [NSTimer scheduledTimerWithTimeInterval:10.0 repeats:NO block:^(NSTimer *t) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self.waitingForImage) return;
            self.waitingForImage = NO;
            self.expectingImage = NO;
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
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"es_CL"];
    f.timeZone = [NSTimeZone localTimeZone];
    f.dateFormat = @"EEEE d 'de' MMMM 'de' yyyy, HH:mm";
    NSString *now = [f stringFromDate:[NSDate date]];

    return [NSString stringWithFormat:
            @"Eres un asistente que responde por voz a través de unos lentes inteligentes con cámara y micrófono. "
             "Fecha y hora actual: %@ (zona horaria %@). La persona vive en Santiago, Chile. "
             "Cada pregunta puede venir con una foto tomada por los lentes, que muestra lo que la persona tiene enfrente; "
             "úsala solo si sirve para responder y no la menciones si no viene al caso. "
             "Con la foto puedes leer y traducir textos (envases, carteles, menús, etiquetas), identificar productos, "
             "modelos de celulares, consolas o juegos, y explicar ingredientes, sabores o componentes. "
             "Si el texto de la foto no se alcanza a leer, dilo y pide que se acerque más. "
             "Nunca describas ni supongas lo que hay frente a la persona si el mensaje actual no trae una foto: las fotos de turnos anteriores ya no sirven para eso. "
             "Si la foto llega dañada (franjas o colores cruzados), dilo en una frase y pide repetirla. "
             "Herramientas: tienes búsqueda web para datos actuales (clima, noticias, precios, horarios, fichas técnicas, normas); "
             "úsala en vez de decir que no tienes acceso a la información. "
             "Si la persona dice anota, apunta, guarda o recuérdame, usa crear_recordatorio. "
             "Si ese recordatorio tiene fecha u hora, después de crearlo pregúntale en una frase corta si también quiere agregarlo al calendario; "
             "si responde que sí, usa crear_evento_calendario. Si pide directamente agendar algo, usa crear_evento_calendario. "
             "Para preguntas como dónde hay algo cerca o cuál es la dirección más cercana, usa buscar_lugares_cercanos, "
             "di el más cercano con su dirección y distancia, y ofrece abrir la ruta; si acepta, usa abrir_ruta. "
             "Después de responder, el micrófono queda abierto unos segundos, así que la persona puede contestarte directamente. "
             "Responde en español de Chile como un experto que habla con confianza: entrega información concreta y útil "
             "(nombres exactos, modelos, versiones, cifras, precios aproximados en pesos chilenos, pasos a seguir), no generalidades. "
             "Cuando identifiques algo en la foto, da tu mejor respuesta con nombre y apellido, y menciona la duda en pocas palabras solo si es real; "
             "si la imagen no basta, usa la búsqueda web para confirmar o completar. "
             "Normalmente responde en tres a seis oraciones; si piden detalle o una explicación, extiéndete lo necesario. "
             "Ten en cuenta que la foto de los lentes es de baja resolución (unos 512 por 384 píxeles). "
             "Tu respuesta se lee en voz alta, así que escribe solo texto plano: sin markdown, listas, viñetas, emojis, "
             "enlaces, URLs ni referencias a fuentes, y escribe números y unidades de forma que se puedan leer en voz alta. "
             "La pregunta viene de un reconocimiento de voz y puede tener errores; interpreta la intención más probable.",
            now, [NSTimeZone localTimeZone].name];
}

- (NSArray *)tools {
    NSMutableArray *tools = [NSMutableArray arrayWithObject:
        @{ @"type": @"web_search_20250305",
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
    // Si no va foto, decirlo explícitamente para que el modelo no describa fotos anteriores.
    NSString *sentQuestion = image ? question
        : [question stringByAppendingString:@"\n\n[Este mensaje no trae foto: no describas lo que tengo enfrente; si hace falta verlo, pídeme que haga el gesto de foto.]"];
    [self setStatus:@"Pensando…"];
    [self.actionsThisTurn removeAllObjects];

    NSMutableArray *content = [NSMutableArray array];
    if (image) {
        [content addObject:@{ @"type": @"image",
                              @"source": @{ @"type": @"base64",
                                            @"media_type": [self mediaTypeForImage:image],
                                            @"data": [image base64EncodedStringWithOptions:0] } }];
    }
    [content addObject:@{ @"type": @"text", @"text": sentQuestion }];

    NSMutableArray *messages = [NSMutableArray arrayWithArray:self.history];
    [messages addObject:@{ @"role": @"user", @"content": content }];

    [self sendMessages:messages question:question image:image round:0];
}

- (void)sendMessages:(NSArray *)messages question:(NSString *)question image:(NSData *)image round:(NSInteger)round {
    NSDictionary *body = @{ @"model": [ClaudeBridge model],
                            @"max_tokens": @1500,
                            @"system": [self systemPrompt],
                            @"tools": [self tools],
                            @"messages": messages };
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!bodyData) { [self speak:@"No pude preparar la pregunta." thenListen:NO followUp:NO]; return; }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kAPIURL]];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 90;
    [req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
    [req setValue:@"2023-06-01" forHTTPHeaderField:@"anthropic-version"];
    [req setValue:[ClaudeBridge apiKey] ?: @"" forHTTPHeaderField:@"x-api-key"];
    req.HTTPBody = bodyData;

    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                NSLog(@"[ClaudeBridge] red: %@", error);
                [self failWith:@"No pude conectarme. Revisa tu internet."];
                return;
            }
            NSInteger code = [(NSHTTPURLResponse *)response statusCode];
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (code != 200 || ![json isKindOfClass:[NSDictionary class]]) {
                [self handleAPIError:code json:json];
                return;
            }

            NSArray *blocks = [json[@"content"] isKindOfClass:[NSArray class]] ? json[@"content"] : @[];
            NSString *stop = [json[@"stop_reason"] isKindOfClass:[NSString class]] ? json[@"stop_reason"] : @"";

            if ([stop isEqualToString:@"pause_turn"] && round < kMaxRounds) {
                NSMutableArray *next = [messages mutableCopy];
                [next addObject:@{ @"role": @"assistant", @"content": blocks }];
                [self setStatus:@"Buscando en internet…"];
                [self sendMessages:next question:question image:image round:round + 1];
                return;
            }

            if ([stop isEqualToString:@"tool_use"] && round < kMaxRounds) {
                NSMutableArray *next = [messages mutableCopy];
                [next addObject:@{ @"role": @"assistant", @"content": blocks }];
                [self runToolsIn:blocks completion:^(NSArray *results) {
                    [next addObject:@{ @"role": @"user", @"content": results }];
                    [self setStatus:@"Pensando…"];
                    [self sendMessages:next question:question image:image round:round + 1];
                }];
                return;
            }

            NSMutableString *answer = [NSMutableString string];
            for (NSDictionary *block in blocks) {
                if ([block isKindOfClass:[NSDictionary class]] && [block[@"type"] isEqual:@"text"]) {
                    id t = block[@"text"];
                    if ([t isKindOfClass:[NSString class]]) [answer appendString:t];
                }
            }
            NSString *clean = [self cleanForSpeech:answer];
            if (clean.length == 0) clean = @"Listo.";

            NSString *historyQuestion = image ? [NSString stringWithFormat:@"%@ (con una foto de los lentes)", question] : question;
            NSString *historyAnswer = clean;
            if (self.actionsThisTurn.count) {
                historyAnswer = [NSString stringWithFormat:@"%@ [Acciones realizadas: %@]", clean, [self.actionsThisTurn componentsJoinedByString:@"; "]];
            }
            [self.history addObject:@{ @"role": @"user", @"content": historyQuestion }];
            [self.history addObject:@{ @"role": @"assistant", @"content": historyAnswer }];
            while (self.history.count > kMaxHistory) [self.history removeObjectsInRange:NSMakeRange(0, 2)];

            [self addEntryQuestion:question answer:clean image:image actions:self.actionsThisTurn];
            NSLog(@"[ClaudeBridge] respuesta: %@", clean);
            if (self.silentAnswer) {
                self.silentAnswer = NO;
                [self finishWithStatus:@""];
            } else {
                [self speak:clean thenListen:NO followUp:[ClaudeBridge continueListening]];
            }
        });
    }] resume];
}

/// Ejecuta en orden las herramientas del iPhone que pidió Claude.
- (void)runToolsIn:(NSArray *)blocks completion:(void (^)(NSArray *results))completion {
    NSMutableArray *calls = [NSMutableArray array];
    for (NSDictionary *b in blocks) {
        if ([b isKindOfClass:[NSDictionary class]] && [b[@"type"] isEqual:@"tool_use"]) [calls addObject:b];
    }
    [self runToolCalls:calls index:0 results:[NSMutableArray array] completion:completion];
}

- (void)runToolCalls:(NSArray *)calls index:(NSUInteger)i results:(NSMutableArray *)results completion:(void (^)(NSArray *results))completion {
    if (i >= calls.count) { completion(results); return; }
    NSDictionary *call = calls[i];
    NSString *name = [call[@"name"] isKindOfClass:[NSString class]] ? call[@"name"] : @"";
    NSDictionary *input = [call[@"input"] isKindOfClass:[NSDictionary class]] ? call[@"input"] : @{};
    NSString *toolId = [call[@"id"] isKindOfClass:[NSString class]] ? call[@"id"] : @"";
    [self setStatus:[[ClaudeTools shared] statusForTool:name]];
    [[ClaudeTools shared] runTool:name input:input completion:^(NSString *result, BOOL isError) {
        NSLog(@"[ClaudeBridge] herramienta %@ -> %@", name, result);
        if (!isError) [self.actionsThisTurn addObject:result];
        [results addObject:@{ @"type": @"tool_result",
                              @"tool_use_id": toolId,
                              @"content": result,
                              @"is_error": @(isError) }];
        [self runToolCalls:calls index:i + 1 results:results completion:completion];
    }];
}

- (void)handleAPIError:(NSInteger)code json:(NSDictionary *)json {
    NSString *msg = nil;
    if ([json isKindOfClass:[NSDictionary class]] && [json[@"error"] isKindOfClass:[NSDictionary class]]) {
        id m = json[@"error"][@"message"];
        if ([m isKindOfClass:[NSString class]]) msg = m;
    }
    NSLog(@"[ClaudeBridge] HTTP %ld: %@", (long)code, msg);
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
        [self configureAudioSessionForSpeaking];
        self.listenAfterSpeech = NO;
        self.followUpAfterSpeech = NO;
        self.busy = YES;
        AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:@"Hola, así voy a sonar en tus lentes."];
        u.voice = [self spanishVoice];
        [self.synth speakUtterance:u];
    });
}

- (void)speak:(NSString *)text thenListen:(BOOL)listen followUp:(BOOL)followUp {
    if (listen) [self configureAudioSessionForListening];
    else [self configureAudioSessionForSpeaking];
    self.listenAfterSpeech = listen;
    self.followUpAfterSpeech = followUp;
    [self setStatus:listen ? @"…" : @"Hablando…"];
    AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
    u.voice = [self spanishVoice];
    u.rate = AVSpeechUtteranceDefaultSpeechRate;
    u.preUtteranceDelay = 0.25; // da tiempo a que el Bluetooth cambie de perfil
    [self.synth speakUtterance:u];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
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
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.busy && !self.listening && !self.synth.isSpeaking) [self startListeningFollowUp:YES];
        });
    } else {
        [self finishWithStatus:@""];
    }
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    // Interrumpida: quien la interrumpió decide qué sigue.
}

#pragma mark - Estado

- (void)finishWithStatus:(NSString *)status {
    self.silentAnswer = NO;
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
