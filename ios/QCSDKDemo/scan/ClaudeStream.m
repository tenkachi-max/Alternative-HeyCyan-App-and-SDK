//
//  ClaudeStream.m
//

#import "ClaudeStream.h"

NSString * const ClaudeStreamErrorDomain = @"ClaudeStreamErrorDomain";

@class ClaudeStream;

/// Una sola sesión para todas las llamadas: reutiliza la conexión segura con la API (se ahorra
/// el "saludo" TLS de cada respuesta). Reparte los avisos de cada tarea a su ClaudeStream.
@interface ClaudeStreamRouter : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, ClaudeStream *> *streams;  // solo en el hilo principal
+ (instancetype)shared;
@end

@interface ClaudeStream () <NSURLSessionDataDelegate>
@property (nonatomic, strong) NSURLRequest *request;
@property (nonatomic, strong, nullable) NSURLSessionDataTask *task;
@property (nonatomic, assign) BOOL cancelled;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, assign) NSInteger status;
@property (nonatomic, assign) BOOL eventStream;
@property (nonatomic, strong) NSMutableData *lineBuffer;      // bytes que aún no forman una línea completa
@property (nonatomic, strong) NSMutableData *rawBody;         // cuerpo completo cuando no es un stream (errores)
@property (nonatomic, strong) NSMutableArray<NSString *> *dataLines;
@property (nonatomic, strong, nullable) NSMutableDictionary *message;
@property (nonatomic, strong) NSMutableArray *blocks;         // NSMutableDictionary o NSNull por índice
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableString *> *jsonBuffers;
@property (nonatomic, assign) BOOL gotStop;
@property (nonatomic, strong, nullable) NSDictionary *sseError;
@property (nonatomic, assign) BOOL protocolError;
@property (nonatomic, strong) NSMutableSet<NSString *> *loggedUnknown;
@property (nonatomic, assign, readwrite) BOOL receivedText;
@end

@implementation ClaudeStream

- (instancetype)initWithRequest:(NSURLRequest *)request {
    if ((self = [super init])) {
        _request = [request copy];
        _lineBuffer = [NSMutableData data];
        _rawBody = [NSMutableData data];
        _dataLines = [NSMutableArray array];
        _blocks = [NSMutableArray array];
        _jsonBuffers = [NSMutableDictionary dictionary];
        _loggedUnknown = [NSMutableSet set];
    }
    return self;
}

+ (NSURLSession *)sharedSession {
    return [ClaudeStreamRouter shared].session;
}

- (void)start {
    NSAssert([NSThread isMainThread], @"ClaudeStream se usa desde el hilo principal");
    ClaudeStreamRouter *router = [ClaudeStreamRouter shared];
    // El tiempo máximo sin recibir datos es el timeoutInterval de la petición.
    self.task = [router.session dataTaskWithRequest:self.request];
    router.streams[@(self.task.taskIdentifier)] = self;
    [self.task resume];
}

- (void)cancel {
    self.cancelled = YES;
    self.textHandler = nil;
    self.blockStartHandler = nil;
    self.logHandler = nil;
    self.completion = nil;
    if (self.task) {
        [[ClaudeStreamRouter shared].streams removeObjectForKey:@(self.task.taskIdentifier)];
        [self.task cancel];
        self.task = nil;
    }
}

- (void)log:(NSString *)line {
    NSLog(@"[ClaudeStream] %@", line);
    if (self.logHandler) self.logHandler(line);
}

#pragma mark - NSURLSessionDataDelegate

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
    self.status = http.statusCode;
    NSString *type = [http valueForHTTPHeaderField:@"Content-Type"] ?: @"";
    self.eventStream = self.status == 200 && [type rangeOfString:@"text/event-stream" options:NSCaseInsensitiveSearch].location != NSNotFound;
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    if (self.cancelled) return;
    if (!self.eventStream) { [self.rawBody appendData:data]; return; }
    [self.lineBuffer appendData:data];
    [self drainLines];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    self.task = nil;
    if (self.cancelled || self.finished) return;
    self.finished = YES;

    if (!error && self.eventStream) {
        // Lo que quedó sin salto de línea final.
        if (self.lineBuffer.length) {
            [self.lineBuffer appendBytes:"\n" length:1];
            [self drainLines];
        }
        [self processLine:@""];
    }

    ClaudeStreamCompletion done = self.completion;
    self.completion = nil;
    self.textHandler = nil;
    self.blockStartHandler = nil;
    if (!done) return;

    if (error) { done(nil, self.status, nil, error); return; }

    if (!self.eventStream) {
        id json = self.rawBody.length ? [NSJSONSerialization JSONObjectWithData:self.rawBody options:0 error:nil] : nil;
        NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
        if (self.status != 200) { done(nil, self.status, dict, nil); return; }
        // Respondió 200 pero sin stream: si es un mensaje completo, sirve igual.
        if ([dict[@"content"] isKindOfClass:[NSArray class]]) {
            [self log:@"La API respondió sin streaming"];
            done(dict, self.status, nil, nil);
            return;
        }
        done(nil, self.status, nil, [NSError errorWithDomain:ClaudeStreamErrorDomain code:ClaudeStreamErrorProtocol
                                                    userInfo:@{ NSLocalizedDescriptionKey: @"respuesta que no es stream" }]);
        return;
    }

    if (self.gotStop && self.message) {
        NSMutableArray *content = [NSMutableArray array];
        for (id b in self.blocks) if ([b isKindOfClass:[NSDictionary class]]) [content addObject:b];
        self.message[@"content"] = content;
        done(self.message, self.status, nil, nil);
        return;
    }
    if (self.sseError) {
        NSDictionary *inner = [self.sseError[@"error"] isKindOfClass:[NSDictionary class]] ? self.sseError[@"error"] : @{};
        NSString *kind = [inner[@"type"] isKindOfClass:[NSString class]] ? inner[@"type"] : @"error";
        done(nil, self.status, self.sseError, [NSError errorWithDomain:ClaudeStreamErrorDomain code:ClaudeStreamErrorEvent
                                                                userInfo:@{ NSLocalizedDescriptionKey: kind }]);
        return;
    }
    ClaudeStreamErrorCode code = self.protocolError ? ClaudeStreamErrorProtocol : ClaudeStreamErrorIncomplete;
    done(nil, self.status, nil, [NSError errorWithDomain:ClaudeStreamErrorDomain code:code
                                                userInfo:@{ NSLocalizedDescriptionKey: self.protocolError ? @"evento ilegible" : @"stream incompleto" }]);
}

#pragma mark - SSE

/// Separa el búfer en líneas. Solo decodifica líneas completas: así un carácter UTF-8
/// partido entre dos paquetes de red no se rompe.
- (void)drainLines {
    const char *bytes = self.lineBuffer.bytes;
    NSUInteger length = self.lineBuffer.length, start = 0;
    for (NSUInteger i = 0; i < length; i++) {
        if (bytes[i] != '\n') continue;
        NSUInteger end = i;
        if (end > start && bytes[end - 1] == '\r') end--;
        NSString *line = [[NSString alloc] initWithBytes:bytes + start length:end - start encoding:NSUTF8StringEncoding];
        if (!line) { self.protocolError = YES; [self log:@"Línea del stream con texto inválido"]; line = @""; }
        start = i + 1;
        [self processLine:line];
        if (self.cancelled) return;
    }
    if (start > 0) [self.lineBuffer replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
}

- (void)processLine:(NSString *)line {
    if (line.length == 0) {
        if (self.dataLines.count) {
            NSString *payload = [self.dataLines componentsJoinedByString:@"\n"];
            [self.dataLines removeAllObjects];
            [self handleEvent:payload];
        }
        return;
    }
    if ([line hasPrefix:@":"]) return;  // comentario
    NSRange colon = [line rangeOfString:@":"];
    NSString *field = colon.location == NSNotFound ? line : [line substringToIndex:colon.location];
    NSString *value = colon.location == NSNotFound ? @"" : [line substringFromIndex:colon.location + 1];
    if ([value hasPrefix:@" "]) value = [value substringFromIndex:1];
    if ([field isEqualToString:@"data"]) [self.dataLines addObject:value];
    // "event:" repite el tipo que ya viene dentro del JSON.
}

- (nullable NSMutableDictionary *)blockAt:(id)indexValue {
    if (![indexValue isKindOfClass:[NSNumber class]]) return nil;
    NSInteger i = [indexValue integerValue];
    if (i < 0 || i >= (NSInteger)self.blocks.count) return nil;
    id b = self.blocks[i];
    return [b isKindOfClass:[NSMutableDictionary class]] ? b : nil;
}

- (void)logUnknown:(NSString *)what {
    if ([self.loggedUnknown containsObject:what]) return;
    [self.loggedUnknown addObject:what];
    [self log:[NSString stringWithFormat:@"Evento no reconocido: %@", what]];
}

- (void)handleEvent:(NSString *)payload {
    id parsed = [NSJSONSerialization JSONObjectWithData:[payload dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data]
                                                options:0 error:nil];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        self.protocolError = YES;
        [self log:@"Evento del stream que no es JSON"];
        return;
    }
    NSDictionary *ev = parsed;
    NSString *type = [ev[@"type"] isKindOfClass:[NSString class]] ? ev[@"type"] : @"";

    if ([type isEqualToString:@"message_start"]) {
        NSDictionary *m = [ev[@"message"] isKindOfClass:[NSDictionary class]] ? ev[@"message"] : @{};
        self.message = [m mutableCopy];
        [self.blocks removeAllObjects];
        [self.jsonBuffers removeAllObjects];

    } else if ([type isEqualToString:@"content_block_start"]) {
        NSDictionary *src = [ev[@"content_block"] isKindOfClass:[NSDictionary class]] ? ev[@"content_block"] : nil;
        if (!src || ![ev[@"index"] isKindOfClass:[NSNumber class]]) { self.protocolError = YES; return; }
        NSInteger index = [ev[@"index"] integerValue];
        if (index < 0 || index > 1000) { self.protocolError = YES; return; }
        NSMutableDictionary *block = [src mutableCopy];
        if ([block[@"text"] isKindOfClass:[NSString class]]) block[@"text"] = [block[@"text"] mutableCopy];
        if ([block[@"thinking"] isKindOfClass:[NSString class]]) block[@"thinking"] = [block[@"thinking"] mutableCopy];
        // tool_use y server_tool_use llegan con "input": {} y el JSON real viene por partes.
        if (block[@"input"]) self.jsonBuffers[@(index)] = [NSMutableString string];
        while ((NSInteger)self.blocks.count <= index) [self.blocks addObject:[NSNull null]];
        self.blocks[index] = block;
        if (self.blockStartHandler) self.blockStartHandler(block);

    } else if ([type isEqualToString:@"content_block_delta"]) {
        NSMutableDictionary *block = [self blockAt:ev[@"index"]];
        NSDictionary *delta = [ev[@"delta"] isKindOfClass:[NSDictionary class]] ? ev[@"delta"] : nil;
        if (!block || !delta) { self.protocolError = YES; return; }
        NSString *dtype = [delta[@"type"] isKindOfClass:[NSString class]] ? delta[@"type"] : @"";
        if ([dtype isEqualToString:@"text_delta"]) {
            NSString *t = [delta[@"text"] isKindOfClass:[NSString class]] ? delta[@"text"] : @"";
            if (![block[@"text"] isKindOfClass:[NSMutableString class]]) block[@"text"] = [NSMutableString string];
            [(NSMutableString *)block[@"text"] appendString:t];
            if (t.length) {
                self.receivedText = YES;
                if (self.textHandler) self.textHandler(t);
            }
        } else if ([dtype isEqualToString:@"input_json_delta"]) {
            NSString *part = [delta[@"partial_json"] isKindOfClass:[NSString class]] ? delta[@"partial_json"] : @"";
            NSMutableString *buf = self.jsonBuffers[ev[@"index"]];
            if (!buf) { buf = [NSMutableString string]; self.jsonBuffers[ev[@"index"]] = buf; }
            [buf appendString:part];
        } else if ([dtype isEqualToString:@"citations_delta"]) {
            // Las citas se guardan en el bloque (deben volver tal cual) pero no se leen en voz alta.
            id citation = delta[@"citation"];
            if (citation) {
                NSMutableArray *list = [block[@"citations"] isKindOfClass:[NSArray class]] ? [block[@"citations"] mutableCopy] : [NSMutableArray array];
                [list addObject:citation];
                block[@"citations"] = list;
            }
        } else if ([dtype isEqualToString:@"thinking_delta"]) {
            NSString *t = [delta[@"thinking"] isKindOfClass:[NSString class]] ? delta[@"thinking"] : @"";
            if (![block[@"thinking"] isKindOfClass:[NSMutableString class]]) block[@"thinking"] = [NSMutableString string];
            [(NSMutableString *)block[@"thinking"] appendString:t];
        } else if ([dtype isEqualToString:@"signature_delta"]) {
            if ([delta[@"signature"] isKindOfClass:[NSString class]]) block[@"signature"] = delta[@"signature"];
        } else {
            [self logUnknown:dtype.length ? dtype : @"delta sin tipo"];
        }

    } else if ([type isEqualToString:@"content_block_stop"]) {
        NSMutableDictionary *block = [self blockAt:ev[@"index"]];
        NSMutableString *buf = [ev[@"index"] isKindOfClass:[NSNumber class]] ? self.jsonBuffers[ev[@"index"]] : nil;
        if (block && buf.length) {
            id input = [NSJSONSerialization JSONObjectWithData:[buf dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            if ([input isKindOfClass:[NSDictionary class]]) block[@"input"] = input;
            else [self log:[NSString stringWithFormat:@"No se pudo leer el input de %@", block[@"name"] ?: block[@"type"]]];
        }

    } else if ([type isEqualToString:@"message_delta"]) {
        if (!self.message) self.message = [NSMutableDictionary dictionary];
        NSDictionary *delta = [ev[@"delta"] isKindOfClass:[NSDictionary class]] ? ev[@"delta"] : @{};
        [delta enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) { self.message[key] = obj; }];
        if ([ev[@"usage"] isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *usage = [self.message[@"usage"] isKindOfClass:[NSDictionary class]] ? [self.message[@"usage"] mutableCopy] : [NSMutableDictionary dictionary];
            [usage addEntriesFromDictionary:ev[@"usage"]];
            self.message[@"usage"] = usage;
        }

    } else if ([type isEqualToString:@"message_stop"]) {
        self.gotStop = YES;

    } else if ([type isEqualToString:@"error"]) {
        self.sseError = ev;
        NSDictionary *inner = [ev[@"error"] isKindOfClass:[NSDictionary class]] ? ev[@"error"] : @{};
        [self log:[NSString stringWithFormat:@"Error dentro del stream: %@", inner[@"type"] ?: @"?"]];

    } else if (![type isEqualToString:@"ping"]) {
        [self logUnknown:type.length ? type : @"evento sin tipo"];
    }
}

@end

#pragma mark - Sesión compartida

@implementation ClaudeStreamRouter

+ (instancetype)shared {
    static ClaudeStreamRouter *router;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ router = [[ClaudeStreamRouter alloc] init]; });
    return router;
}

- (instancetype)init {
    if ((self = [super init])) {
        _streams = [NSMutableDictionary dictionary];
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.HTTPMaximumConnectionsPerHost = 4;
        // Los avisos llegan en el hilo principal, igual que el resto de ClaudeBridge.
        _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    }
    return self;
}

- (ClaudeStream *)streamFor:(NSURLSessionTask *)task {
    return self.streams[@(task.taskIdentifier)];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    ClaudeStream *stream = [self streamFor:dataTask];
    if (stream) [stream URLSession:session dataTask:dataTask didReceiveResponse:response completionHandler:completionHandler];
    else completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    [[self streamFor:dataTask] URLSession:session dataTask:dataTask didReceiveData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    ClaudeStream *stream = [self streamFor:task];
    [self.streams removeObjectForKey:@(task.taskIdentifier)];
    [stream URLSession:session task:task didCompleteWithError:error];
}

@end
