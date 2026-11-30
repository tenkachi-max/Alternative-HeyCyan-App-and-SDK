//
//  GlassesVoiceStream.h
//  La voz de los lentes como datos (sin el micrófono de iOS). Con el modo "reconocimiento
//  de voz" del SDK, los lentes mandan por Bluetooth LE (característica DE5BF729-…) paquetes
//  `bc 59 28 00 <2 bytes> <40 bytes Opus>`: Opus SILK 16 kHz, 20 ms cada uno (50 por
//  segundo). Si no reciben el "latido de voz" cada segundo, cortan a los ~5 s.
//  Como no usa el micrófono del iPhone, funciona con la app en segundo plano, sin el punto
//  naranja y sin pasar los lentes a modo llamada.
//

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface GlassesVoiceStream : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL active;

/// Empieza a recibir la voz. onAudio recibe audio de 16 kHz mono (float) en el hilo principal.
/// onFailure se llama si no llega audio a tiempo o los lentes no están conectados; la
/// escucha ya quedó detenida.
- (void)startWithAudio:(void (^)(AVAudioPCMBuffer *buffer))onAudio
               failure:(void (^)(NSString *reason))onFailure;

/// Deja de recibir y apaga el modo de voz de los lentes.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
