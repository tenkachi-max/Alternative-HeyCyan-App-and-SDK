//
//  SettingsViewController.m
//

#import "SettingsViewController.h"
#import "AppUI.h"
#import "ClaudeBridge.h"
#import "GlassesHub.h"
#import "QCScanViewController.h"
#import "ViewController.h"

#pragma mark - Registro de eventos

@interface GlassesEventLogViewController : UITableViewController
@end

@implementation GlassesEventLogViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Eventos de los lentes";
    self.tableView.backgroundColor = [AppUI background];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"Copiar" style:UIBarButtonItemStylePlain target:self action:@selector(copyLog)],
        [[UIBarButtonItem alloc] initWithTitle:@"Borrar" style:UIBarButtonItemStylePlain target:self action:@selector(clearLog)],
    ];
    [[NSNotificationCenter defaultCenter] addObserver:self.tableView selector:@selector(reloadData) name:GlassesHubDidChangeNotification object:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX((NSInteger)1, (NSInteger)[GlassesHub shared].eventLog.count);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"Usa los botones de los lentes y mira qué aparece aquí.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = [AppUI card];
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    cell.textLabel.textColor = [AppUI textPrimary];
    NSArray *log = [GlassesHub shared].eventLog;
    cell.textLabel.text = log.count ? log[indexPath.row] : @"Todavía no llegan señales.";
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)copyLog {
    [UIPasteboard generalPasteboard].string = [[GlassesHub shared].eventLog componentsJoinedByString:@"\n"];
    self.title = @"Copiado";
}

- (void)clearLog {
    [[GlassesHub shared] clearEventLog];
}

@end

typedef NS_ENUM(NSInteger, SettingsSection) {
    SettingsSectionClaude = 0,
    SettingsSectionGlasses,
    SettingsSectionVoice,
    SettingsSectionHistory,
    SettingsSectionCount,
};

@implementation SettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Configuración";
    self.tableView.backgroundColor = [AppUI background];
    [[NSNotificationCenter defaultCenter] addObserver:self.tableView selector:@selector(reloadData) name:GlassesHubDidChangeNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[GlassesHub shared] claimDelegates];
    [self.tableView reloadData];
}

#pragma mark - Datos

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return SettingsSectionCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case SettingsSectionClaude:  return 3;
        case SettingsSectionGlasses: return 4;
        case SettingsSectionVoice:   return 2;
        case SettingsSectionHistory: return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case SettingsSectionClaude:  return @"Claude";
        case SettingsSectionGlasses: return @"Lentes";
        case SettingsSectionVoice:   return @"Voz";
        case SettingsSectionHistory: return @"Historial";
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == SettingsSectionClaude) {
        return @"La clave se guarda cifrada en el llavero de este iPhone. Sonnet es el equilibrio recomendado; Haiku responde más rápido y cuesta menos.";
    }
    if (section == SettingsSectionVoice) {
        return @"Para una voz femenina más natural, descarga en Ajustes del iPhone > Accesibilidad > Contenido leído > Voces > Español la versión \"Premium\" o \"Mejorada\" de Paulina (México), Mónica (España) o Marisol (EE. UU.). Después elígela aquí arriba.";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [AppUI card];
    cell.textLabel.textColor = [AppUI textPrimary];
    cell.detailTextLabel.textColor = [AppUI textSecondary];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

    GlassesHub *hub = [GlassesHub shared];
    switch (indexPath.section) {
        case SettingsSectionClaude:
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Clave de API";
                cell.detailTextLabel.text = [ClaudeBridge apiKey] ? @"Guardada" : @"Falta";
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Modelo";
                cell.detailTextLabel.text = [ClaudeBridge model];
            } else {
                cell.textLabel.text = @"Seguir escuchando al responder";
                cell.textLabel.adjustsFontSizeToFitWidth = YES;
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [ClaudeBridge continueListening];
                sw.onTintColor = [AppUI accent];
                [sw addTarget:self action:@selector(followUpChanged:) forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
            break;
        case SettingsSectionGlasses:
            if (indexPath.row == 0) {
                cell.textLabel.text = hub.state == QCStateConnected ? @"Vincular otros lentes" : @"Buscar y vincular lentes";
                cell.detailTextLabel.text = hub.state == QCStateConnected ? (hub.deviceName ?: @"Conectado") : @"Sin conexión";
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Herramientas avanzadas";
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"Eventos de los lentes";
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)hub.eventLog.count];
            } else {
                cell.textLabel.text = @"Desvincular lentes";
                cell.textLabel.textColor = [UIColor systemRedColor];
                cell.accessoryType = UITableViewCellAccessoryNone;
            }
            break;
        case SettingsSectionVoice:
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Voz";
                cell.detailTextLabel.text = [ClaudeBridge currentVoiceName];
            } else {
                cell.textLabel.text = @"Descargar voces más naturales";
            }
            break;
        case SettingsSectionHistory:
            cell.textLabel.text = @"Borrar historial y capturas";
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.accessoryType = UITableViewCellAccessoryNone;
            break;
    }
    return cell;
}

#pragma mark - Acciones

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    switch (indexPath.section) {
        case SettingsSectionClaude:
            if (indexPath.row == 0) [self editApiKey];
            else if (indexPath.row == 1) [self chooseModel:indexPath];
            break;
        case SettingsSectionGlasses:
            if (indexPath.row == 0) [self.navigationController pushViewController:[QCScanViewController new] animated:YES];
            else if (indexPath.row == 1) [self.navigationController pushViewController:[ViewController new] animated:YES];
            else if (indexPath.row == 2) [self.navigationController pushViewController:[[GlassesEventLogViewController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
            else [self confirmUnbind];
            break;
        case SettingsSectionVoice:
            if (indexPath.row == 0) [self chooseVoice:indexPath];
            else [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
            break;
        case SettingsSectionHistory:
            [self confirmClearHistory];
            break;
    }
}

- (void)followUpChanged:(UISwitch *)sw {
    [ClaudeBridge setContinueListening:sw.on];
}

- (void)editApiKey {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Clave de API"
                                                                   message:@"Pega tu clave de console.anthropic.com (empieza con sk-ant-)."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = [ClaudeBridge apiKey] ? @"Clave guardada (vacío = mantener)" : @"sk-ant-...";
        tf.secureTextEntry = YES;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancelar" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Guardar" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *key = weakAlert.textFields.firstObject.text ?: @"";
        if (key.length) [ClaudeBridge setApiKey:key];
        [self.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)chooseModel:(NSIndexPath *)indexPath {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Modelo de Claude"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *options = @[ @[ @"Sonnet 5.5 (recomendado)", @"claude-sonnet-5-5" ],
                          @[ @"Haiku 5.5 (más rápido)", @"claude-haiku-5-5" ],
                          @[ @"Opus 5.5 (más capaz)", @"claude-opus-5-5" ],
                          @[ @"Fable 5.2 (el más capaz, más caro)", @"claude-fable-5-2" ] ];
    for (NSArray *o in options) {
        [sheet addAction:[UIAlertAction actionWithTitle:o[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [ClaudeBridge setModel:o[1]];
            [self.tableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancelar" style:UIAlertActionStyleCancel handler:nil]];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    sheet.popoverPresentationController.sourceView = cell ?: self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)chooseVoice:(NSIndexPath *)indexPath {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Voz del asistente"
                                                                   message:@"Las voces premium o mejoradas suenan mucho más naturales."
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Automática (mejor voz femenina)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [ClaudeBridge setVoiceIdentifier:nil];
        [[ClaudeBridge shared] previewVoice];
        [self.tableView reloadData];
    }]];
    NSArray<AVSpeechSynthesisVoice *> *voices = [ClaudeBridge spanishVoices];
    NSUInteger count = MIN((NSUInteger)14, voices.count);
    for (NSUInteger i = 0; i < count; i++) {
        AVSpeechSynthesisVoice *v = voices[i];
        NSString *quality = v.quality == AVSpeechSynthesisVoiceQualityPremium ? @" · premium"
                          : v.quality == AVSpeechSynthesisVoiceQualityEnhanced ? @" · mejorada" : @"";
        NSString *gender = v.gender == AVSpeechSynthesisVoiceGenderFemale ? @"♀ " : (v.gender == AVSpeechSynthesisVoiceGenderMale ? @"♂ " : @"");
        NSString *title = [NSString stringWithFormat:@"%@%@ (%@)%@", gender, v.name, v.language, quality];
        NSString *identifier = v.identifier;
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [ClaudeBridge setVoiceIdentifier:identifier];
            [[ClaudeBridge shared] previewVoice];
            [self.tableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancelar" style:UIAlertActionStyleCancel handler:nil]];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    sheet.popoverPresentationController.sourceView = cell ?: self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirmUnbind {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"¿Desvincular los lentes?"
                                                               message:@"Podrás volver a vincularlos desde Inicio."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancelar" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Desvincular" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [[GlassesHub shared] unbind];
        [self.tableView reloadData];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)confirmClearHistory {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"¿Borrar el historial?"
                                                               message:@"Se borrarán todas las preguntas, respuestas y fotos guardadas en la app. Los recordatorios y eventos ya creados no se tocan."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancelar" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Borrar" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [[ClaudeBridge shared] clearEntries];
        [[ClaudeBridge shared] resetConversation];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

@end
