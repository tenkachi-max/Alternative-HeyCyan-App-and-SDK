//
//  LensSpeechPlayer.m
//

#import "LensSpeechPlayer.h"
#import <AudioToolbox/AudioToolbox.h>

static NSString * const kEnhancedKey = @"LensVoiceEnhanced";
static NSString * const kRateKey     = @"LensVoiceRate";
static NSString * const kGainKey     = @"LensVoiceExtraGain";
static NSString * const kClarityKey  = @"LensVoiceClarity";

static const NSTimeInterval kFirstBufferTimeout = 4.0;  // si la voz no se genera, usar la normal
static const NSTimeInterval kEndOfSpeechGap     = 2.5;  // sin más audio = terminó de generarse

@interface LensSpeechPlayer ()
@property (nonatomic, strong) AVSpeechSynthesizer *synth;
@property (nonatomic, strong, nullable) AVAudioEngine *engine;
@property (nonatomic, strong, nullable) AVAudioPlayerNode *player;
@property (nonatomic, strong, nullable) AVAudioFormat *graphFormat;
@property (nonatomic, strong, nullable) AVAudioConverter *converter;
@property (nonatomic, copy, nullable) void (^completion)(BOOL played);
@property (nonatomic, strong, nullable) NSTimer *watchdog;
@property (nonatomic, assign) NSUInteger token;
@property (nonatomic, assign) NSTimeInterval leadIn;
@property (nonatomic, assign) BOOL gotAudio;
@property (nonatomic, assign) BOOL generationEnded;
@property (nonatomic, assign) NSInteger pendingBuffers;
@property (nonatomic, assign, readwrite) BOOL isSpeaking;
@property (nonatomic, strong) NSMutableArray<AVAudioPCMBuffer *> *buffers; // lo generado, por si hay que repetir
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
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(engineConfigChanged:)
                                                     name:AVAudioEngineConfigurationChangeNotification object:nil];
    }
    return self;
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
    NSAssert([NSThread isMainThread], @"LensSpeechPlayer se usa desde el hilo principal");
    [self teardown];
    NSUInteger t = ++self.token;
    self.completion = completion;
    self.leadIn = leadIn;
    self.gotAudio = NO;
    self.generationEnded = NO;
    self.pendingBuffers = 0;
    self.rebuilds = 0;
    self.buffers = [NSMutableArray array];
    self.isSpeaking = YES;
    [self armWatchdog:kFirstBufferTimeout token:t];

    __weak typeof(self) weakSelf = self;
    [self.synth writeUtterance:utterance toBufferCallback:^(AVAudioBuffer *buffer) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf handleBuffer:buffer token:t]; });
    }];
}

- (void)stop {
    self.token++;
    self.completion = nil;
    [self teardown];
}

- (void)armWatchdog:(NSTimeInterval)interval token:(NSUInteger)t {
    [self.watchdog invalidate];
    __weak typeof(self) weakSelf = self;
    self.watchdog = [NSTimer scheduledTimerWithTimeInterval:interval repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || t != self.token) return;
        if (!self.gotAudio) { [self finish:t played:NO]; return; }
        self.generationEnded = YES;
        [self checkDone:t];
    }];
}

- (void)handleBuffer:(AVAudioBuffer *)buffer token:(NSUInteger)t {
    if (t != self.token) return;
    AVAudioPCMBuffer *pcm = [buffer isKindOfClass:[AVAudioPCMBuffer class]] ? (AVAudioPCMBuffer *)buffer : nil;
    if (!pcm || pcm.frameLength == 0) {
        // Un búfer vacío marca el final de la frase.
        if (!self.gotAudio) { [self finish:t played:NO]; return; }
        self.generationEnded = YES;
        [self checkDone:t];
        return;
    }
    if (!self.gotAudio) {
        self.gotAudio = YES;
        self.sourceFormat = pcm.format;
        if (![self buildGraphForFormat:pcm.format]) { [self finish:t played:NO]; return; }
        if (self.leadIn > 0) [self scheduleSilence:self.leadIn token:t];
    }
    AVAudioPCMBuffer *ready = [self convert:pcm];
    if (!ready) { [self finish:t played:NO]; return; }
    [self.buffers addObject:ready];
    [self schedule:ready token:t];
    [self armWatchdog:kEndOfSpeechGap token:t];
}

- (void)schedule:(AVAudioPCMBuffer *)buffer token:(NSUInteger)t {
    self.pendingBuffers++;
    NSUInteger gen = self.graphGen;
    __weak typeof(self) weakSelf = self;
    [self.player scheduleBuffer:buffer completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack
              completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || t != self.token || gen != self.graphGen) return;
            self.pendingBuffers--;
            [self checkDone:t];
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
    [self schedule:silence token:t];
}

- (void)checkDone:(NSUInteger)t {
    if (t != self.token) return;
    if (self.generationEnded && self.pendingBuffers <= 0) [self finish:t played:YES];
}

- (void)finish:(NSUInteger)t played:(BOOL)played {
    if (t != self.token) return;
    void (^done)(BOOL) = self.completion;
    self.completion = nil;
    self.token++;
    [self teardown];
    if (done) done(played);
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
}

- (void)engineConfigChanged:(NSNotification *)note {
    if (note.object != self.engine) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.isSpeaking || !self.engine || !self.sourceFormat) return;
        // Cambió la ruta de audio (el Bluetooth pasó de perfil): el motor se detuvo y lo
        // programado se perdió. Se rearma y se repite la frase desde el principio.
        NSUInteger t = self.token;
        if (self.rebuilds >= 2) { [self finish:t played:NO]; return; }
        self.rebuilds++;
        if (self.engine.isRunning) [self.engine stop];
        self.graphGen++;
        self.pendingBuffers = 0;
        if (![self buildGraphForFormat:self.sourceFormat]) { [self finish:t played:NO]; return; }
        [self scheduleSilence:0.3 token:t];
        for (AVAudioPCMBuffer *b in self.buffers) [self schedule:b token:t];
        if (self.generationEnded) [self checkDone:t];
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
