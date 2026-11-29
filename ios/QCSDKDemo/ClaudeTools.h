//
//  ClaudeTools.h
//  Herramientas que Claude puede usar desde el iPhone:
//  recordatorios, calendario, lugares cercanos y rutas en Mapas.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ClaudeTools : NSObject

+ (instancetype)shared;

/// Definiciones de herramientas para la API de Claude.
- (NSArray<NSDictionary *> *)toolDefinitions;

/// Texto corto para mostrar mientras se ejecuta la herramienta.
- (NSString *)statusForTool:(NSString *)name;

/// Ejecuta una herramienta. El resultado (texto) se entrega en el hilo principal.
- (void)runTool:(NSString *)name
          input:(NSDictionary *)input
     completion:(void (^)(NSString *result, BOOL isError))completion;

@end

NS_ASSUME_NONNULL_END
