//
//  VoiceCorrections.h
//  Correcciones de voz: cuando el reconocimiento entiende mal una palabra ("nuño a" en vez de
//  "Ñuñoa"), la persona la corrige en el chat y la app la reemplaza sola en las próximas
//  preguntas. Se guarda solo en el iPhone, en Documents/correcciones_voz.json.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Se publica cuando cambian las correcciones.
extern NSString * const VoiceCorrectionsChangedNotification;

@interface VoiceCorrections : NSObject

+ (instancetype)shared;

/// Cada una: de (NSString, lo que se entendió mal), a (NSString, lo correcto), fecha (NSDate). La más nueva primero.
@property (nonatomic, readonly) NSArray<NSDictionary *> *items;

/// Compara lo que se entendió con la versión corregida y guarda los reemplazos de palabras.
/// Devuelve los reemplazos guardados ("de → a"), vacío si no hubo cambios de palabras.
- (NSArray<NSString *> *)learnFrom:(NSString *)heard corrected:(NSString *)corrected NS_SWIFT_NAME(learn(from:corrected:));
/// Aplica las correcciones guardadas a una frase recién escuchada.
- (NSString *)apply:(NSString *)text;
/// Palabras correctas, para dárselas como pista al reconocimiento de voz.
- (NSArray<NSString *> *)preferredWords;
- (void)removeAtIndex:(NSUInteger)index NS_SWIFT_NAME(remove(at:));
- (void)removeAll;

@end

NS_ASSUME_NONNULL_END
