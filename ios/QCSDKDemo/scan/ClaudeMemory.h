//
//  ClaudeMemory.h
//  Memoria personal: lo que la persona le pide al asistente que recuerde ("estacioné en el -2").
//  Se guarda solo en el iPhone, en Documents/memoria.json.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Se publica cuando cambia la memoria.
extern NSString * const ClaudeMemoryChangedNotification;

@interface ClaudeMemory : NSObject

+ (instancetype)shared;

/// Recuerdos, el más reciente primero. Cada uno: id (NSString), texto (NSString), fecha (NSDate).
@property (nonatomic, readonly) NSArray<NSDictionary *> *items;

/// Guarda un recuerdo y devuelve su id.
- (NSString *)addText:(NSString *)text;
/// Recuerdos cuyo texto contiene alguna palabra de la consulta (sin importar tildes ni mayúsculas).
- (NSArray<NSDictionary *> *)search:(NSString *)query;
- (BOOL)removeId:(NSString *)identifier;
- (void)removeAll;

/// Toda la memoria como texto (JSON), para copiarla y pasarla a otra instalación de la app.
- (NSString *)exportText;
/// Agrega los recuerdos de un texto exportado (sin duplicar los que ya están). Devuelve cuántos
/// agregó, o -1 si el texto no es una memoria exportada.
- (NSInteger)importText:(NSString *)text;

/// Bloque de texto para el system prompt (los más recientes), o nil si no hay recuerdos.
- (nullable NSString *)promptBlock;
/// "viernes 29 de noviembre, 22:40", para decirlo en voz alta.
- (NSString *)spokenDate:(NSDate *)date;

@end

NS_ASSUME_NONNULL_END
