//
//  ClaudeBridge.m
//  QCSDKDemo
//

#import "ClaudeBridge.h"
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>

static NSString * const kKeychainService  = @"lentes.claude.bridge";
static NSString * const kKeychainAccount  = @"anthropic-api-key";
static NSString * const kModelDefaultsKey = @"ClaudeBridgeModel";
static NSString * const kDefaultModel     = @"claude-sonnet-5-5";
static NSString * const kAPIURL           = @"https://api.anthropic.com/v1/messages";

static const NSTimeInterval kNoSpeechTimeout  = 6.0;   // si no dices nada
static const NSTimeInterval kSilenceAfterTalk = 1.6;   // pausa que cierra la pregunta
static const NSTimeInterval kMaxListen        = 15.0;  // tope de grabación
static const NSUInteger     kMaxHistory       = 10;    // mensajes de texto recordados

@interface ClaudeBridge () <AVSpeechSynthesizerDelegate>
@property (nonatomic, strong) AVSpeechSynthesizer *synth;
@property (nonatomic, strong) AVAudioEngine *engine;
@property (nonatomic, strong, nullable) SFSpeechRecognizer *recognizer;
@property (nonatomic, strong, nullable) SFSpeechAudioBufferRecognitionRequest *request;
@property (nonatomic, strong, nullable) SFSpeechRecognitionTask *task;
@property (nonatomic, strong, nullable) NSData *pendingImage;
@property (nonatomic, copy) NSString *transcript;
@property (nonatomic, strong, nullable) NSTimer *silenceTimer;
@property (nonatomic, strong, nullable) NSTimer *maxTimer;
@property (nonatomic, assign) BOOL listening;
@property (nonatomic, assign) BOOL listenAfterSpeech;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *history;
@property (nonatomic, assign, readwrite) BOOL busy;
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
        _transcript = @"";
        _bgTask = UIBackgroundTaskInvalid;
    }
    return self;
}

#pragma mark - Ajustes (llavero y modelo)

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
    if (clean.length) {
        [[NSUserDefaults standardUserDefaults] setObject:clean forKey:kModelDefaultsKey];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:kModelDefaultsKey];
    }
}

- (void)resetConversation {
    [self.history removeAllObjects];
    [self setStatus:@"Conversación nueva"];
}

#pragma mark - Entradas

- (void)handleGlassesImage:(NSData *)imageData {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self startQuestionWithImage:imageData];
    });
}

- (void)askWithoutImage {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self startQuestionWithImage:nil];
    });
}

- (void)startQuestionWithImage:(NSData *)imageData {
    if (self.busy) {
        if (self.listening && imageData) {
            // Llegó otra foto mientras escuchábamos: usamos la más reciente.
            self.pendingImage = imageData;
            return;
        }
        if (self.synth.isSpeaking) {
            // Interrumpir la respuesta anterior y empezar una nueva pregunta.
            self.listenAfterSpeech = NO;
            [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        } else {
            return; // todavía pensando la respuesta anterior
        }
    }

    self.busy = YES;
    self.pendingImage = imageData;
    [self beginBackgroundTask];

    if ([ClaudeBridge apiKey] == nil) {
        [self speak:@"Falta configurar la clave de la API. Toca el botón Claude en la app." thenListen:NO];
        return;
    }

    [self requestPermissions:^(BOOL granted) {
        if (!granted) {
            [self speak:@"Necesito permiso de micrófono y de reconocimiento de voz. Revísalo en Ajustes." thenListen:NO];
            return;
        }
        if (![self configureAudioSession]) {
            [self finishWithStatus:@"Error de audio"];
            return;
        }
        [self speak:@"Te escucho" thenListen:YES];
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
    if (![session setCategory:AVAudioSessionCategoryPlayback
                         mode:AVAudioSessionModeSpokenAudio
                      options:0
                        error:&error]) {
        NSLog(@"[ClaudeBridge] setCategory(playback) error: %@", error);
        return NO;
    }
    return [session setActive:YES error:&error];
}

/// Para escuchar: perfil manos libres (HFP), usa el micrófono de los lentes.
- (BOOL)configureAudioSession {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    AVAudioSessionCategoryOptions opts = AVAudioSessionCategoryOptionAllowBluetooth |
                                         AVAudioSessionCategoryOptionDefaultToSpeaker;
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord
                         mode:AVAudioSessionModeDefault
                      options:opts
                        error:&error]) {
        NSLog(@"[ClaudeBridge] setCategory error: %@", error);
        return NO;
    }
    if (![session setActive:YES error:&error]) {
        NSLog(@"[ClaudeBridge] setActive error: %@", error);
        return NO;
    }
    // Preferir el micrófono de los lentes (Bluetooth manos libres).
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

- (void)startListening {
    if (!self.recognizer || !self.recognizer.isAvailable) {
        [self speak:@"El reconocimiento de voz no está disponible ahora." thenListen:NO];
        return;
    }

    self.transcript = @"";
    SFSpeechAudioBufferRecognitionRequest *req = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    req.shouldReportPartialResults = YES;
    if (self.recognizer.supportsOnDeviceRecognition) {
        req.requiresOnDeviceRecognition = YES;
    }
    self.request = req;

    // Motor nuevo en cada pregunta: evita formatos de audio viejos si cambió la ruta Bluetooth.
    self.engine = [[AVAudioEngine alloc] init];
    AVAudioInputNode *input = self.engine.inputNode;
    AVAudioFormat *format = [input outputFormatForBus:0];
    if (format.sampleRate <= 0 || format.channelCount == 0) {
        [self speak:@"No pude abrir el micrófono." thenListen:NO];
        return;
    }
    [input removeTapOnBus:0];
    [input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
        [req appendAudioPCMBuffer:buffer];
    }];

    [self.engine prepare];
    NSError *error = nil;
    if (![self.engine startAndReturnError:&error]) {
        NSLog(@"[ClaudeBridge] engine start error: %@", error);
        [input removeTapOnBus:0];
        [self speak:@"No pude abrir el micrófono." thenListen:NO];
        return;
    }

    self.listening = YES;
    [self setStatus:@"Escuchando…"];

    __weak typeof(self) weakSelf = self;
    self.task = [self.recognizer recognitionTaskWithRequest:req resultHandler:^(SFSpeechRecognitionResult *result, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || !self.listening) return;
            if (result) {
                self.transcript = result.bestTranscription.formattedString ?: @"";
                [self restartSilenceTimer:kSilenceAfterTalk];
                if (result.isFinal) {
                    [self finishListening];
                    return;
                }
            }
            if (err) {
                [self finishListening];
            }
        });
    }];

    [self restartSilenceTimer:kNoSpeechTimeout];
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

- (void)finishListening {
    if (!self.listening) return;
    self.listening = NO;
    [self.silenceTimer invalidate]; self.silenceTimer = nil;
    [self.maxTimer invalidate];     self.maxTimer = nil;

    if (self.engine.isRunning) [self.engine stop];
    [self.engine.inputNode removeTapOnBus:0];
    [self.request endAudio];
    [self.task cancel];
    self.task = nil;
    self.request = nil;

    NSString *question = [self.transcript stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSData *image = self.pendingImage;
    self.pendingImage = nil;

    if (question.length == 0) {
        if (image) {
            question = @"Describe brevemente lo que estoy viendo.";
        } else {
            [self speak:@"No te escuché." thenListen:NO];
            return;
        }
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
    return @"Estás respondiendo por voz a través de unos lentes inteligentes con cámara. "
            "Cada pregunta puede venir con una foto tomada por los lentes, que muestra lo que la persona tiene enfrente; "
            "úsala solo si sirve para responder. "
            "Responde en español de Chile, de forma breve y directa: entre una y cuatro oraciones, salvo que te pidan más detalle. "
            "Tu respuesta se lee en voz alta, así que escribe solo texto plano: sin markdown, listas, viñetas, emojis, "
            "enlaces ni símbolos especiales, y escribe los números y unidades de forma que se puedan leer en voz alta. "
            "La pregunta viene de un reconocimiento de voz y puede tener errores; interpreta la intención más probable.";
}

- (void)askClaude:(NSString *)question image:(NSData *)image {
    [self setStatus:@"Pensando…"];

    NSMutableArray *content = [NSMutableArray array];
    if (image) {
        [content addObject:@{ @"type": @"image",
                              @"source": @{ @"type": @"base64",
                                            @"media_type": [self mediaTypeForImage:image],
                                            @"data": [image base64EncodedStringWithOptions:0] } }];
    }
    [content addObject:@{ @"type": @"text", @"text": question }];

    NSMutableArray *messages = [NSMutableArray arrayWithArray:self.history];
    [messages addObject:@{ @"role": @"user", @"content": content }];

    NSDictionary *body = @{ @"model": [ClaudeBridge model],
                            @"max_tokens": @600,
                            @"system": [self systemPrompt],
                            @"messages": messages };

    NSError *jsonError = nil;
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:&jsonError];
    if (!bodyData) {
        [self speak:@"No pude preparar la pregunta." thenListen:NO];
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kAPIURL]];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 60;
    [req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
    [req setValue:@"2023-06-01" forHTTPHeaderField:@"anthropic-version"];
    [req setValue:[ClaudeBridge apiKey] ?: @"" forHTTPHeaderField:@"x-api-key"];
    req.HTTPBody = bodyData;

    NSString *historyQuestion = image ? [NSString stringWithFormat:@"%@ (con una foto de los lentes)", question] : question;

    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                NSLog(@"[ClaudeBridge] red: %@", error);
                [self speak:@"No pude conectarme. Revisa tu internet." thenListen:NO];
                return;
            }
            NSInteger code = [(NSHTTPURLResponse *)response statusCode];
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (code != 200 || ![json isKindOfClass:[NSDictionary class]]) {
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
                else if (code == 404) spoken = @"El modelo configurado no existe. Revisa el nombre del modelo.";
                else if (code == 429 || code == 529) spoken = @"El servicio está saturado. Intenta de nuevo en un momento.";
                else spoken = [NSString stringWithFormat:@"Error %ld de la API.", (long)code];
                [self setStatus:[NSString stringWithFormat:@"Error %ld: %@", (long)code, msg ?: @""]];
                [self speak:spoken thenListen:NO];
                return;
            }

            NSMutableString *answer = [NSMutableString string];
            NSArray *blocks = [json[@"content"] isKindOfClass:[NSArray class]] ? json[@"content"] : @[];
            for (NSDictionary *block in blocks) {
                if ([block isKindOfClass:[NSDictionary class]] && [block[@"type"] isEqual:@"text"]) {
                    [answer appendString:block[@"text"] ?: @""];
                }
            }
            NSString *clean = [self cleanForSpeech:answer];
            if (clean.length == 0) clean = @"No tengo una respuesta para eso.";

            [self.history addObject:@{ @"role": @"user", @"content": historyQuestion }];
            [self.history addObject:@{ @"role": @"assistant", @"content": clean }];
            while (self.history.count > kMaxHistory) {
                [self.history removeObjectsInRange:NSMakeRange(0, 2)];
            }

            NSLog(@"[ClaudeBridge] respuesta: %@", clean);
            [self speak:clean thenListen:NO];
        });
    }] resume];
}

- (NSString *)cleanForSpeech:(NSString *)text {
    NSString *t = text;
    for (NSString *s in @[@"**", @"__", @"`", @"#"]) {
        t = [t stringByReplacingOccurrencesOfString:s withString:@""];
    }
    return [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

#pragma mark - Voz

- (AVSpeechSynthesisVoice *)spanishVoice {
    AVSpeechSynthesisVoice *best = nil;
    NSArray<NSString *> *preferred = @[@"es-MX", @"es-US", @"es-CL", @"es-ES"];
    for (NSString *lang in preferred) {
        for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
            if (![v.language isEqualToString:lang]) continue;
            if (!best || v.quality > best.quality) best = v;
        }
        if (best) return best;
    }
    return [AVSpeechSynthesisVoice voiceWithLanguage:@"es-MX"];
}

- (void)speak:(NSString *)text thenListen:(BOOL)listen {
    if (listen) {
        [self configureAudioSession];
    } else {
        [self configureAudioSessionForSpeaking];
    }
    self.listenAfterSpeech = listen;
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
        [self startListening];
    } else {
        [self finishWithStatus:@""];
    }
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    // Interrumpida por una pregunta nueva: no cerramos la sesión de audio.
}

#pragma mark - Estado

- (void)finishWithStatus:(NSString *)status {
    self.busy = NO;
    self.listening = NO;
    [self deactivateAudioSession];
    [self setStatus:status];
    [self endBackgroundTask];
}

- (void)setStatus:(NSString *)status {
    void (^handler)(NSString *) = self.statusHandler;
    if (!handler) return;
    if ([NSThread isMainThread]) handler(status);
    else dispatch_async(dispatch_get_main_queue(), ^{ handler(status); });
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
