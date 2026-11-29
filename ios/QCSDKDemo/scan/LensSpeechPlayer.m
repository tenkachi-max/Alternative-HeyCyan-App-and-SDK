//
//  LensSpeechPlayer.m
//

#import "LensSpeechPlayer.h"
#import <AudioToolbox/AudioToolbox.h>

static NSString * const kEnhancedKey = @"LensVoiceEnhanced";
static NSString * const kRateKey     = @"LensVoiceRate";
static NSString * const kGainKey     = @"LensVoiceExtraGain";
static NSString * const kClarityKey  = @"LensVoiceClarity";

static const NSTimeInterval kFirstBufferTimeout = 4.0;  // si la frase no se genera, usar la voz normal
static const NSTimeInterval kEndOfSpeechGap     = 2.5;  // sin más audio = la frase terminó de generarse

@interface LensSpeechPlayer ()
@property (nonatomic, strong) AVSpeechSynthesizer *synth;
@property (nonatomic, strong, nullable) AVAudioEngine *engine;
@property (nonatomic, strong, nullable) AVAudioPlayerNode *player;
@property (nonatomic, strong, nullable) AVAudioFormat *graphFormat;
@property (nonatomic, strong, nullable) AVAudioConverter *converter;
@property (nonatomic, copy, nullable) void (^completion)(BOOL ok, NSArray<AVSpeechUtterance *> *unspoken);
@property (nonatomic, strong, nullable) NSTimer *watchdog;
@property (nonatomic, assign) NSUInteger token;          // cambia con cada cola nueva o con stop
@property (nonatomic, assign) NSTimeInterval leadIn;
@property (nonatomic, assign) BOOL queueOpen;            // hay una cola en curso
@property (nonatomic, assign) BOOL queueClosed;          // no vendrán más frases
@property (nonatomic, assign) BOOL anyAudio;             // ya se generó audio de alguna frase
@property (nonatomic, strong) NSMutableArray<AVSpeechUtterance *> *pending;  // frases por generar
@property (nonatomic, strong, nullable) AVSpeechUtterance *current;         // frase que se está generando
@property (nonatomic, assign) BOOL currentGotAudio;
@property (nonatomic, assign) NSUInteger sentenceToken;  // descarta búferes de una frase abandonada
@property (nonatomic, assign) NSInteger pendingBuffers;  // programados y aún no reproducidos (incluye silencios)
@property (nonatomic, strong) NSMutableArray<NSArray *> *unplayed;  // @[búfer, frase] que aún no suenan
@property (nonatomic, assign, readwrite) BOOL isSpeaking;
@property (nonatomic, strong, nullable) AVAudioFormat *sourceFormat;
@property (nonatomic, assign) NSUInteger graphGen;
@property (nonatomic, assign) NSInteger rebuilds;
@end

@implementation LensSpeechPlayer

+ (instancetype)shared {
    static LensSpeechPlayer *p;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [[LensSpeechPlayer alloc] init]; });
    return p;
}

- (instancetype)init {
    if ((self = [super init])) {
        _synth = [[AVSpeechSynthesizer alloc] init];
        _pending = [NSMutableArray array];
        _unplayed = [NSMutableArray array];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(engineConfigChanged:)
                                                     name:AVAudioEngineConfigurationChangeNotification object:nil];
    }
    return self;
}

- (void)log:(NSString *)line {
    NSLog(@"[LensSpeechPlayer] %@", line);
    if (self.logHandler) self.logHandler(line);
}

#pragma mark - Ajustes

+ (BOOL)enhancedVoice {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kEnhancedKey];
    return v ? [v boolValue] : YES;
}
+ (void)setEnhancedVoice:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:kEnhancedKey]; }

+ (float)speechRateFactor {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kRateKey];
    float f = v ? [v floatValue] : 1.0f;
    return MAX(0.8f, MIN(1.3f, f));
}
+ (void)setSpeechRateFactor:(float)f { [[NSUserDefaults standardUserDefaults] setFloat:f forKey:kRateKey]; }

+ (float)extraVolumeDB {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kGainKey];
    float f = v ? [v floatValue] : 4.0f;
    return MAX(0.0f, MIN(10.0f, f));
}
+ (void)setExtraVolumeDB:(float)f { [[NSUserDefaults standardUserDefaults] setFloat:f forKey:kGainKey]; }

+ (float)clarityDB {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kClarityKey];
    float f = v ? [v floatValue] : 5.0f;
    return MAX(0.0f, MIN(9.0f, f));
}
+ (void)setClarityDB:(float)f { [[NSUserDefaults standardUserDefaults] setFloat:f forKey:kClarityKey]; }

#pragma mark - Hablar

- (void)speak:(AVSpeechUtterance *)utterance leadIn:(NSTimeInterval)leadIn completion:(void (^)(BOOL))completion {
    [self beginQueueWithLeadIn:leadIn completion:^(BOOL ok, NSArray<AVSpeechUtterance *> *unspoken) {
        if (completion) completion(ok);
    }];
    [self enqueue:utterance];
    [self finishQueue];
}

- (void)beginQueueWithLeadIn:(NSTimeInterval)leadIn
                  completion:(void (^)(BOOL, NSArray<AVSpeechUtterance *> *))completion {
    NSAssert([NSThread isMainThread], @"LensSpeechPlayer se usa desde el hilo principal");
    [self teardown];
    self.token++;
    self.completion = completion;
    self.leadIn = leadIn;
    self.queueOpen = YES;
    self.queueClosed = NO;
    self.anyAudio = NO;
    self.current = nil;
    self.pendingBuffers = 0;
    self.rebuilds = 0;
    self.sourceFormat = nil;
    self.isSpeaking = YES;
}

- (void)enqueue:(AVSpeechUtterance *)utterance {
    NSAssert([NSThread isMainThread], @"LensSpeechPlayer se usa desde el hilo principal");
    if (!self.queueOpen || self.queueClosed) return;
    [self.pending addObject:utterance];
    [self generateNext];
}

- (void)finishQueue {
    if (!self.queueOpen) return;
    self.queueClosed = YES;
    [self checkDone];
}

- (void)stop {
    self.token++;
    self.completion = nil;
    [self teardown];
}

/// Genera la siguiente frase de la cola. Se generan de a una (más rápido que lo que
/// tarda en sonar), así que la siguiente queda lista mientras suena la anterior.
- (void)generateNext {
    if (!self.queueOpen || self.current) return;
    if (self.pending.count == 0) { [self checkDone]; return; }
    AVSpeechUtterance *u = self.pending.firstObject;
    [self.pending removeObjectAtIndex:0];
    self.current = u;
    self.currentGotAudio = NO;
    NSUInteger t = self.token, s = ++self.sentenceToken;
    [self armWatchdog:kFirstBufferTimeout token:t sentence:s];
    __weak typeof(self) weakSelf = self;
    [self.synth writeUtterance:u toBufferCallback:^(AVAudioBuffer *buffer) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf handleBuffer:buffer token:t sentence:s]; });
    }];
}

- (void)armWatchdog:(NSTimeInterval)interval token:(NSUInteger)t sentence:(NSUInteger)s {
    [self.watchdog invalidate];
    __weak typeof(self) weakSelf = self;
    self.watchdog = [NSTimer scheduledTimerWithTimeInterval:interval repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.token || s != self.sentenceToken || !self.current) return;
        if (!self.currentGotAudio) {
            [self log:@"Una frase no generó audio a tiempo"];
            [self fail:t];
            return;
        }
        // Dejó de llegar audio sin el búfer vacío final: dar la frase por terminada.
        if (self.synth.isSpeaking) [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
        [self sentenceGenerated:t];
    }];
}

- (void)handleBuffer:(AVAudioBuffer *)buffer token:(NSUInteger)t sentence:(NSUInteger)s {
    if (t != self.token || s != self.sentenceToken || !self.current) return;
    AVAudioPCMBuffer *pcm = [buffer isKindOfClass:[AVAudioPCMBuffer class]] ? (AVAudioPCMBuffer *)buffer : nil;
    if (!pcm || pcm.frameLength == 0) {
        // Un búfer vacío marca el final de la frase.
        if (!self.currentGotAudio) {
            [self log:@"Una frase terminó sin audio"];
            [self fail:t];
            return;
        }
        [self sentenceGenerated:t];
        return;
    }
    if (!self.engine) {
        self.sourceFormat = pcm.format;
        if (![self buildGraphForFormat:pcm.format]) { [self fail:t]; return; }
        if (self.leadIn > 0) [self scheduleSilence:self.leadIn token:t];
    }
    AVAudioPCMBuffer *ready = [self convert:pcm];
    if (!ready) { [self fail:t]; return; }
    self.currentGotAudio = YES;
    self.anyAudio = YES;
    [self schedule:ready owner:self.current token:t];
    [self armWatchdog:kEndOfSpeechGap token:t sentence:s];
}

- (void)sentenceGenerated:(NSUInteger)t {
    if (t != self.token) return;
    [self.watchdog invalidate];
    self.watchdog = nil;
    self.current = nil;
    [self generateNext];
}

- (void)schedule:(AVAudioPCMBuffer *)buffer owner:(nullable AVSpeechUtterance *)owner token:(NSUInteger)t {
    self.pendingBuffers++;
    NSArray *entry = owner ? @[buffer, owner] : nil;
    if (entry) [self.unplayed addObject:entry];
    NSUInteger gen = self.graphGen;
    __weak typeof(self) weakSelf = self;
    [self.player scheduleBuffer:buffer completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack
              completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || t != self.token || gen != self.graphGen) return;
            self.pendingBuffers--;
            if (entry) [self.unplayed removeObjectIdenticalTo:entry];
            [self checkDone];
        });
    }];
}

- (void)scheduleSilence:(NSTimeInterval)seconds token:(NSUInteger)t {
    AVAudioFrameCount frames = (AVAudioFrameCount)(self.graphFormat.sampleRate * seconds);
    AVAudioPCMBuffer *silence = [[AVAudioPCMBuffer alloc] initWithPCMFormat:self.graphFormat frameCapacity:frames];
    if (!silence) return;
    silence.frameLength = frames;
    for (AVAudioChannelCount c = 0; c < self.graphFormat.channelCount; c++) {
        memset(silence.floatChannelData[c], 0, frames * sizeof(float));
    }
    [self schedule:silence owner:nil token:t];
}

- (void)checkDone {
    if (!self.queueOpen) return;
    if (self.queueClosed && !self.current && self.pending.count == 0 && self.pendingBuffers <= 0) {
        [self finish:self.token ok:YES unspoken:@[]];
    }
}

/// La voz optimizada dejó de funcionar: entregar las frases que no alcanzaron a sonar.
- (void)fail:(NSUInteger)t {
    if (t != self.token) return;
    NSMutableArray<AVSpeechUtterance *> *unspoken = [NSMutableArray array];
    for (NSArray *entry in self.unplayed) {
        AVSpeechUtterance *u = entry[1];
        if ([unspoken indexOfObjectIdenticalTo:u] == NSNotFound) [unspoken addObject:u];
    }
    if (self.current && [unspoken indexOfObjectIdenticalTo:self.current] == NSNotFound) [unspoken addObject:self.current];
    [unspoken addObjectsFromArray:self.pending];
    [self finish:t ok:NO unspoken:unspoken];
}

- (void)finish:(NSUInteger)t ok:(BOOL)ok unspoken:(NSArray<AVSpeechUtterance *> *)unspoken {
    if (t != self.token) return;
    void (^done)(BOOL, NSArray<AVSpeechUtterance *> *) = self.completion;
    self.completion = nil;
    self.token++;
    [self teardown];
    if (done) done(ok, unspoken);
}

- (void)teardown {
    [self.watchdog invalidate];
    self.watchdog = nil;
    if (self.synth.isSpeaking) [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    if (self.player) [self.player stop];
    if (self.engine.isRunning) [self.engine stop];
    self.engine = nil;
    self.player = nil;
    self.converter = nil;
    self.graphGen++;
    self.isSpeaking = NO;
    self.queueOpen = NO;
    self.queueClosed = NO;
    self.current = nil;
    [self.pending removeAllObjects];
    [self.unplayed removeAllObjects];
    self.pendingBuffers = 0;
}

- (void)engineConfigChanged:(NSNotification *)note {
    if (note.object != self.engine) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.isSpeaking || !self.engine || !self.sourceFormat) return;
        // Cambió la ruta de audio (el Bluetooth pasó de perfil): el motor se detuvo y lo
        // programado se perdió. Se rearma y se repite lo que aún no había sonado.
        NSUInteger t = self.token;
        if (self.rebuilds >= 2) { [self log:@"La ruta de audio cambió demasiadas veces"]; [self fail:t]; return; }
        self.rebuilds++;
        [self log:@"Cambió la ruta de audio mientras hablaba: se rearma la voz"];
        if (self.engine.isRunning) [self.engine stop];
        self.graphGen++;
        self.pendingBuffers = 0;
        NSArray<NSArray *> *again = [self.unplayed copy];
        [self.unplayed removeAllObjects];
        if (![self buildGraphForFormat:self.sourceFormat]) {
            [self.unplayed addObjectsFromArray:again];
            [self fail:t];
            return;
        }
        [self scheduleSilence:0.3 token:t];
        for (NSArray *entry in again) [self schedule:entry[0] owner:entry[1] token:t];
        [self checkDone];
    });
}

#pragma mark - Cadena de audio

- (BOOL)buildGraphForFormat:(AVAudioFormat *)source {
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:source.sampleRate
                                                                         channels:MAX((AVAudioChannelCount)1, source.channelCount)];
    if (!fmt) return NO;
    @try {
        AVAudioEngine *engine = [[AVAudioEngine alloc] init];
        AVAudioPlayerNode *player = [[AVAudioPlayerNode alloc] init];

        // Ecualizador: graves fuera, menos "barro", más presencia.
        AVAudioUnitEQ *eq = [[AVAudioUnitEQ alloc] initWithNumberOfBands:4];
        AVAudioUnitEQFilterParameters *hp = eq.bands[0];
        hp.filterType = AVAudioUnitEQFilterTypeHighPass; hp.frequency = 170; hp.bypass = NO;
        AVAudioUnitEQFilterParameters *mud = eq.bands[1];
        mud.filterType = AVAudioUnitEQFilterTypeParametric; mud.frequency = 320; mud.bandwidth = 1.0; mud.gain = -2.5; mud.bypass = NO;
        AVAudioUnitEQFilterParameters *presence = eq.bands[2];
        presence.filterType = AVAudioUnitEQFilterTypeParametric; presence.frequency = 3000; presence.bandwidth = 1.4;
        presence.gain = [LensSpeechPlayer clarityDB]; presence.bypass = NO;
        AVAudioUnitEQFilterParameters *air = eq.bands[3];
        air.filterType = AVAudioUnitEQFilterTypeHighShelf; air.frequency = 7000; air.gain = 1.5; air.bypass = NO;

        AudioComponentDescription dynDesc = { kAudioUnitType_Effect, kAudioUnitSubType_DynamicsProcessor,
                                              kAudioUnitManufacturer_Apple, 0, 0 };
        AVAudioUnitEffect *compressor = [[AVAudioUnitEffect alloc] initWithAudioComponentDescription:dynDesc];
        AudioComponentDescription limDesc = { kAudioUnitType_Effect, kAudioUnitSubType_PeakLimiter,
                                              kAudioUnitManufacturer_Apple, 0, 0 };
        AVAudioUnitEffect *limiter = [[AVAudioUnitEffect alloc] initWithAudioComponentDescription:limDesc];

        [engine attachNode:player];
        [engine attachNode:eq];
        [engine attachNode:compressor];
        [engine attachNode:limiter];
        [engine connect:player to:eq format:fmt];
        [engine connect:eq to:compressor format:fmt];
        [engine connect:compressor to:limiter format:fmt];
        [engine connect:limiter to:engine.mainMixerNode format:fmt];

        // Compresor: empareja el volumen de las sílabas para que nada se pierda en la calle.
        AudioUnit dyn = compressor.audioUnit;
        AudioUnitSetParameter(dyn, 0 /* Threshold */,   kAudioUnitScope_Global, 0, -24.0, 0);
        AudioUnitSetParameter(dyn, 1 /* HeadRoom */,    kAudioUnitScope_Global, 0, 7.0, 0);
        AudioUnitSetParameter(dyn, 4 /* AttackTime */,  kAudioUnitScope_Global, 0, 0.003, 0);
        AudioUnitSetParameter(dyn, 5 /* ReleaseTime */, kAudioUnitScope_Global, 0, 0.12, 0);
        AudioUnitSetParameter(dyn, 6 /* OverallGain */, kAudioUnitScope_Global, 0, 5.0, 0);
        // Limitador: el volumen extra entra aquí, sin pasar de 0 dBFS.
        AudioUnit lim = limiter.audioUnit;
        AudioUnitSetParameter(lim, 0 /* AttackTime */, kAudioUnitScope_Global, 0, 0.002, 0);
        AudioUnitSetParameter(lim, 1 /* DecayTime */,  kAudioUnitScope_Global, 0, 0.06, 0);
        AudioUnitSetParameter(lim, 2 /* PreGain */,    kAudioUnitScope_Global, 0, [LensSpeechPlayer extraVolumeDB], 0);

        [engine prepare];
        NSError *error = nil;
        if (![engine startAndReturnError:&error]) {
            NSLog(@"[LensSpeechPlayer] no arrancó el motor: %@", error);
            return NO;
        }
        [player play];
        self.engine = engine;
        self.player = player;
        self.graphFormat = fmt;
        self.converter = nil;
        return YES;
    } @catch (NSException *e) {
        NSLog(@"[LensSpeechPlayer] error armando el audio: %@", e);
        return NO;
    }
}

- (nullable AVAudioPCMBuffer *)convert:(AVAudioPCMBuffer *)pcm {
    if ([pcm.format isEqual:self.graphFormat]) return pcm;
    if (!self.converter || ![self.converter.inputFormat isEqual:pcm.format]) {
        self.converter = [[AVAudioConverter alloc] initFromFormat:pcm.format toFormat:self.graphFormat];
    }
    if (!self.converter) return nil;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:self.graphFormat frameCapacity:pcm.frameLength];
    if (!out) return nil;
    NSError *error = nil;
    if (![self.converter convertToBuffer:out fromBuffer:pcm error:&error]) {
        NSLog(@"[LensSpeechPlayer] conversión falló: %@", error);
        return nil;
    }
    return out;
}

@end
