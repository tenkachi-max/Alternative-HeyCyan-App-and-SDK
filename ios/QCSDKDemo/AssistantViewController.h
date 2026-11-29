//
//  AssistantViewController.h
//  Pestaña IA: historial de preguntas y respuestas.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AssistantViewController : UIViewController
@end

/// Detalle de una captura: foto grande, pregunta, respuesta y acciones.
@interface EntryDetailViewController : UIViewController
- (instancetype)initWithEntry:(NSDictionary *)entry;
@end

NS_ASSUME_NONNULL_END
