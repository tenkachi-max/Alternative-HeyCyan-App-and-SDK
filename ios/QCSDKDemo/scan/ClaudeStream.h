//
//  ClaudeStream.h
//  Una llamada a la API de Claude con "stream": true. Lee los eventos SSE a medida
//  que llegan, avisa cada trozo de texto y, al final, entrega el mensaje armado con
//  los mismos bloques que devolvería la API sin streaming (texto con citas,
//  tool_use, server_tool_use, web_search_tool_result, thinking…), listo para
//  devolverlo tal cual en el siguiente turno.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const ClaudeStreamErrorDomain;

typedef NS_ENUM(NSInteger, ClaudeStreamErrorCode) {
    /// La conexión terminó sin el evento message_stop.
    ClaudeStreamErrorIncomplete = 1,
    /// La API mandó un evento "error" en medio del stream (por ejemplo, overloaded_error).
    ClaudeStreamErrorEvent      = 2,
    /// La respuesta no venía como text/event-stream o un evento no se pudo leer.
    ClaudeStreamErrorProtocol   = 3,
};

/// message: el mensaje completo (content, stop_reason, stop_details, usage…) si llegó message_stop.
/// status: código HTTP (0 si no hubo respuesta). errorBody: cuerpo del error HTTP o del evento "error".
/// error: falla de red (NSURLErrorDomain) o del stream (ClaudeStreamErrorDomain). Todo en el hilo principal.
typedef void (^ClaudeStreamCompletion)(NSDictionary * _Nullable message, NSInteger status,
                                       NSDictionary * _Nullable errorBody, NSError * _Nullable error);

@interface ClaudeStream : NSObject

- (instancetype)initWithRequest:(NSURLRequest *)request;
- (instancetype)init NS_UNAVAILABLE;

/// Cada trozo de texto (text_delta) apenas llega. Las citas no pasan por aquí.
@property (nonatomic, copy, nullable) void (^textHandler)(NSString *delta);
/// Empieza un bloque nuevo (sirve para mostrar "Buscando en internet…").
@property (nonatomic, copy, nullable) void (^blockStartHandler)(NSDictionary *block);
/// Para el Registro de eventos (tipos de evento desconocidos, etc.).
@property (nonatomic, copy, nullable) void (^logHandler)(NSString *line);
@property (nonatomic, copy, nullable) ClaudeStreamCompletion completion;

/// YES si ya llegó al menos un trozo de texto.
@property (nonatomic, readonly) BOOL receivedText;

/// La sesión que usan todas las llamadas (para reutilizar la misma conexión con la API).
+ (NSURLSession *)sharedSession;

- (void)start;
/// Corta la conexión. Después de esto no se llama a ningún handler.
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
