//
//  GlassesVoiceStream.m
//

#import "GlassesVoiceStream.h"
#import "GlassesHub.h"
#import "QCCentralManager.h"
#import <QCSDK/QCSDKCmdCreator.h>
#import <CoreBluetooth/CoreBluetooth.h>

static const NSTimeInterval kFirstAudioTimeout = 2.5;  // si no llega audio, usar el micrófono de siempre
static const NSTimeInterval kReactivateAfter   = 1.0;  // sin audio este tiempo: volver a pedir el modo
static const NSTimeInterval kGiveUpAfter       = 3.5;  // sin audio este tiempo: se cortó

#pragma mark - Intermediario del delegado Bluetooth

/// Se pone delante del delegado del SDK para ver los paquetes de voz (el SDK no los publica).
/// Todo lo demás se le pasa igual al SDK.
@interface VoiceStreamDelegateProxy : NSProxy <CBPeripheralDelegate>
@property (nonatomic, strong, nullable) id target;
// atomic: se lee en el hilo de Bluetooth y se cambia en el principal.
@property (atomic, copy, nullable) void (^onValue)(NSData *value);
- (instancetype)initWithTarget:(nullable id)target;
@end

@implementation VoiceStreamDelegateProxy

- (instancetype)initWithTarget:(id)target {
    _target = target;
    return self;
}

- (BOOL)respondsToSelector:(SEL)sel {
    if (sel == @selector(peripheral:didUpdateValueForCharacteristic:error:)) return YES;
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
    NSData *value = characteristic.value;
    void (^onValue)(NSData *) = self.onValue;
    if (!error && value.length >= 6 && onValue) {
        const uint8_t *b = value.bytes;
        if (b[0] == 0xBC && b[1] == 0x59) onValue(value);
    }
    if ([self.target respondsToSelector:_cmd]) [self.target peripheral:peripheral didUpdateValueForCharacteristic:characteristic error:error];
}

@end

#pragma mark - Voz por datos

@interface GlassesVoiceStream ()
@property (nonatomic, assign, readwrite) BOOL active;
@property (nonatomic, strong, nullable) VoiceStreamDelegateProxy *proxy;
@property (nonatomic, copy, nullable) void (^onAudio)(AVAudioPCMBuffer *);
@property (nonatomic, copy, nullable) void (^onFailure)(NSString *);
@property (nonatomic, strong, nullable) NSTimer *keepAlive;
@property (nonatomic, strong, nullable) NSDate *startedAt;
@property (nonatomic, strong, nullable) NSDate *lastAudioAt;
@property (nonatomic, strong, nullable) NSDate *lastReactivation;
@property (nonatomic, assign) NSInteger ticks;
@property (nonatomic, assign) NSInteger packets;
@property (nonatomic, assign) NSInteger decodeErrors;
@property (nonatomic, assign) NSInteger reactivations;
@property (nonatomic, strong, nullable) AVAudioFormat *opusFormat;
@property (nonatomic, strong, nullable) AVAudioFormat *pcmFormat;
@property (nonatomic, strong, nullable) AVAudioConverter *converter;
- (void)handlePacket:(NSData *)value;
- (void)tick;
- (void)failWith:(NSString *)reason;
@end

@implementation GlassesVoiceStream

+ (instancetype)shared {
    static GlassesVoiceStream *stream;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ stream = [[GlassesVoiceStream alloc] init]; });
    return stream;
}

- (void)log:(NSString *)line {
    NSLog(@"[GlassesVoiceStream] %@", line);
    [[GlassesHub shared] logEvent:[@"Voz por datos: " stringByAppendingString:line]];
}

- (BOOL)prepareDecoder {
    if (!self.converter) {
        AudioStreamBasicDescription asbd = {0};
        asbd.mSampleRate = 16000;
        asbd.mFormatID = kAudioFormatOpus;
        asbd.mChannelsPerFrame = 1;
        asbd.mFramesPerPacket = 320;  // 20 ms a 16 kHz
        self.opusFormat = [[AVAudioFormat alloc] initWithStreamDescription:&asbd];
        self.pcmFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:16000 channels:1 interleaved:NO];
        if (self.opusFormat && self.pcmFormat) {
            self.converter = [[AVAudioConverter alloc] initFromFormat:self.opusFormat toFormat:self.pcmFormat];
        }
    }
    [self.converter reset];
    return self.converter != nil;
}

- (void)startWithAudio:(void (^)(AVAudioPCMBuffer *))onAudio failure:(void (^)(NSString *))onFailure {
    [self stop];
    CBPeripheral *peripheral = [QCCentralManager shared].connectedPeripheral;
    if ([GlassesHub shared].state != QCStateConnected || !peripheral) {
        onFailure(@"los lentes no están conectados");
        return;
    }
    if (![self prepareDecoder]) {
        onFailure(@"iOS no aceptó el formato de audio de los lentes");
        return;
    }
    // Ponerse delante del delegado del SDK (otra vez si el SDK lo cambió al reconectar).
    if (!self.proxy || peripheral.delegate != (id)self.proxy) {
        self.proxy = [[VoiceStreamDelegateProxy alloc] initWithTarget:peripheral.delegate];
        peripheral.delegate = self.proxy;
    }
    __weak typeof(self) weakSelf = self;
    self.proxy.onValue = ^(NSData *value) {
        if ([NSThread isMainThread]) [weakSelf handlePacket:value];
        else dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf handlePacket:value]; });
    };

    self.onAudio = onAudio;
    self.onFailure = onFailure;
    self.active = YES;
    self.startedAt = [NSDate date];
    self.lastAudioAt = nil;
    self.lastReactivation = nil;
    self.ticks = 0;
    self.packets = 0;
    self.decodeErrors = 0;
    self.reactivations = 0;

    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognition success:^{} fail:^(NSInteger mode) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf log:[NSString stringWithFormat:@"los lentes rechazaron el modo de voz (modo actual %ld)", (long)mode]];
        });
    }];
    // Cada 0,5 s: latido de voz una vez por segundo y revisar que siga llegando audio.
    self.keepAlive = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        [weakSelf tick];
    }];
}

- (void)tick {
    if (!self.active) return;
    self.ticks++;
    if (self.ticks % 2 == 0) [QCSDKCmdCreator sendVoiceHeartbeatWithFinished:^(BOOL ok, NSError *error) {}];
    NSDate *now = [NSDate date];
    if (!self.lastAudioAt) {
        if ([now timeIntervalSinceDate:self.startedAt] > kFirstAudioTimeout) {
            [self failWith:[NSString stringWithFormat:@"no llegó audio de los lentes en %.1f s", kFirstAudioTimeout]];
        }
        return;
    }
    NSTimeInterval silent = [now timeIntervalSinceDate:self.lastAudioAt];
    if (silent > kGiveUpAfter) {
        [self failWith:[NSString stringWithFormat:@"el audio se cortó (%.1f s sin datos)", silent]];
        return;
    }
    BOOL recently = self.lastReactivation && [now timeIntervalSinceDate:self.lastReactivation] < 2.0;
    if (silent > kReactivateAfter && !recently) {
        self.lastReactivation = now;
        self.reactivations++;
        [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognition success:^{} fail:^(NSInteger mode) {}];
    }
}

/// Un aviso Bluetooth puede traer uno o más paquetes `bc 59 <largo> <2 bytes> <Opus>`.
- (void)handlePacket:(NSData *)value {
    if (!self.active) return;
    const uint8_t *b = value.bytes;
    NSUInteger offset = 0;
    while (offset + 6 <= value.length && b[offset] == 0xBC) {
        NSUInteger length = b[offset + 2] | (b[offset + 3] << 8);
        if (length == 0 || offset + 6 + length > value.length) break;
        if (b[offset + 1] == 0x59) {
            NSData *opus = [value subdataWithRange:NSMakeRange(offset + 6, length)];
            if (!self.lastAudioAt) {
                [self log:[NSString stringWithFormat:@"primer audio a los %.2f s", [[NSDate date] timeIntervalSinceDate:self.startedAt]]];
            }
            self.lastAudioAt = [NSDate date];
            self.packets++;
            [self decode:opus];
            if (!self.active) return;
        }
        offset += 6 + length;
    }
}

- (void)decode:(NSData *)opus {
    AVAudioCompressedBuffer *packet = [[AVAudioCompressedBuffer alloc] initWithFormat:self.opusFormat packetCapacity:1 maximumPacketSize:opus.length];
    memcpy(packet.data, opus.bytes, opus.length);
    packet.byteLength = (UInt32)opus.length;
    packet.packetCount = 1;
    packet.packetDescriptions[0].mStartOffset = 0;
    packet.packetDescriptions[0].mDataByteSize = (UInt32)opus.length;
    packet.packetDescriptions[0].mVariableFramesInPacket = 0;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:self.pcmFormat frameCapacity:1920];
    __block BOOL given = NO;
    NSError *error = nil;
    AVAudioConverterOutputStatus status = [self.converter convertToBuffer:out error:&error withInputFromBlock:
        ^AVAudioBuffer *(AVAudioPacketCount count, AVAudioConverterInputStatus *inputStatus) {
            if (given) { *inputStatus = AVAudioConverterInputStatus_NoDataNow; return nil; }
            given = YES;
            *inputStatus = AVAudioConverterInputStatus_HaveData;
            return packet;
        }];
    if (status == AVAudioConverterOutputStatus_Error) {
        if (self.decodeErrors++ == 0) [self log:[NSString stringWithFormat:@"error al decodificar (%@)", error.localizedDescription ?: @"?"]];
        return;
    }
    if (out.frameLength && self.onAudio) self.onAudio(out);
}

- (void)failWith:(NSString *)reason {
    void (^failure)(NSString *) = self.onFailure;
    [self log:reason];
    [self stop];
    if (failure) failure(reason);
}

- (void)stop {
    if (!self.active) return;
    self.active = NO;
    self.onAudio = nil;
    self.onFailure = nil;
    self.proxy.onValue = nil;  // el intermediario queda puesto: solo deja de mirar
    [self.keepAlive invalidate];
    self.keepAlive = nil;
    [QCSDKCmdCreator setDeviceMode:QCOperatorDeviceModeSpeechRecognitionStop success:^{} fail:^(NSInteger mode) {}];
    NSTimeInterval duration = self.startedAt ? [[NSDate date] timeIntervalSinceDate:self.startedAt] : 0;
    [self log:[NSString stringWithFormat:@"terminó: %ld paquetes (%.1f s de voz) en %.1f s%@%@", (long)self.packets,
               self.packets * 0.02, duration,
               self.reactivations ? [NSString stringWithFormat:@", %ld reactivaciones", (long)self.reactivations] : @"",
               self.decodeErrors ? [NSString stringWithFormat:@", %ld paquetes con error", (long)self.decodeErrors] : @""]];
}

@end
