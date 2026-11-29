//
//  AssistantViewController.m
//

#import "AssistantViewController.h"
#import "AppUI.h"
#import "ClaudeBridge.h"
#import "GlassesHub.h"

static NSString *FormatDate(NSDate *date) {
    if (![date isKindOfClass:[NSDate class]]) return @"";
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"es_CL"];
    f.dateFormat = [[NSCalendar currentCalendar] isDateInToday:date] ? @"'Hoy,' HH:mm" : @"d MMM, HH:mm";
    return [f stringFromDate:date];
}

#pragma mark - Celda

@interface EntryCell : UITableViewCell
@property (nonatomic, strong) UIImageView *thumb;
@property (nonatomic, strong) UILabel *question;
@property (nonatomic, strong) UILabel *answer;
@property (nonatomic, strong) UILabel *meta;
@property (nonatomic, strong) NSLayoutConstraint *thumbWidth;
- (void)configureWithEntry:(NSDictionary *)entry;
@end

@implementation EntryCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = [UIColor clearColor];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        UIView *card = [AppUI cardView];
        [self.contentView addSubview:card];

        self.thumb = [[UIImageView alloc] init];
        self.thumb.translatesAutoresizingMaskIntoConstraints = NO;
        self.thumb.contentMode = UIViewContentModeScaleAspectFill;
        self.thumb.clipsToBounds = YES;
        self.thumb.layer.cornerRadius = 12;

        self.question = [[UILabel alloc] init];
        self.question.textColor = [AppUI textPrimary];
        self.question.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        self.question.numberOfLines = 2;

        self.answer = [[UILabel alloc] init];
        self.answer.textColor = [AppUI textSecondary];
        self.answer.font = [UIFont systemFontOfSize:15];
        self.answer.numberOfLines = 4;

        self.meta = [[UILabel alloc] init];
        self.meta.textColor = [AppUI accent];
        self.meta.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        self.meta.numberOfLines = 2;

        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[self.question, self.answer, self.meta]];
        texts.translatesAutoresizingMaskIntoConstraints = NO;
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 6;

        [card addSubview:self.thumb];
        [card addSubview:texts];

        self.thumbWidth = [self.thumb.widthAnchor constraintEqualToConstant:64];
        [NSLayoutConstraint activateConstraints:@[
            [card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
            [card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6],
            [card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [self.thumb.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
            [self.thumb.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
            self.thumbWidth,
            [self.thumb.heightAnchor constraintEqualToConstant:64],
            [texts.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
            [texts.leadingAnchor constraintEqualToAnchor:self.thumb.trailingAnchor constant:12],
            [texts.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
            [texts.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
            [card.heightAnchor constraintGreaterThanOrEqualToConstant:92],
        ]];
    }
    return self;
}

- (void)configureWithEntry:(NSDictionary *)entry {
    UIImage *img = [[ClaudeBridge shared] imageForEntry:entry];
    self.thumb.image = img;
    self.thumb.hidden = (img == nil);
    self.thumbWidth.constant = img ? 64 : 0;
    self.question.text = entry[@"pregunta"];
    self.answer.text = entry[@"respuesta"];
    NSString *actions = entry[@"acciones"];
    NSString *date = FormatDate(entry[@"fecha"]);
    self.meta.text = actions.length ? [NSString stringWithFormat:@"%@ · %@", date, actions] : date;
}

@end

#pragma mark - Pestaña IA

@interface AssistantViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) NSArray<NSDictionary *> *items;
@end

@implementation AssistantViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"IA";
    self.view.backgroundColor = [AppUI background];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"mic.fill"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(askTapped)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Nueva"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(newConversation)];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusLabel.textColor = [AppUI accent];
    self.statusLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.numberOfLines = 2;
    [self.view addSubview:self.statusLabel];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 110;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    [self.tableView registerClass:[EntryCell class] forCellReuseIdentifier:@"entry"];
    [self.view addSubview:self.tableView];

    self.emptyLabel = [[UILabel alloc] init];
    self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.emptyLabel.text = @"Aún no hay conversaciones.\n\nHaz el gesto de IA en los lentes para preguntar sobre lo que ves, o toca el micrófono para preguntar solo con la voz.";
    self.emptyLabel.textColor = [AppUI textSecondary];
    self.emptyLabel.font = [UIFont systemFontOfSize:15];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.numberOfLines = 0;
    [self.view addSubview:self.emptyLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.statusLabel.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:4],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.tableView.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:4],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.emptyLabel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [self.emptyLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:32],
        [self.emptyLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-32],
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reload) name:ClaudeBridgeEntriesNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(statusChanged:) name:ClaudeBridgeStatusNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[GlassesHub shared] claimDelegates];
    self.statusLabel.text = [ClaudeBridge shared].lastStatus;
    [self reload];
}

- (void)reload {
    self.items = [ClaudeBridge shared].entries;
    self.emptyLabel.hidden = self.items.count > 0;
    [self.tableView reloadData];
}

- (void)statusChanged:(NSNotification *)note {
    self.statusLabel.text = note.userInfo[@"status"];
}

- (void)askTapped { [[ClaudeBridge shared] askWithoutImage]; }

- (void)newConversation {
    [[ClaudeBridge shared] resetConversation];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    EntryCell *cell = [tableView dequeueReusableCellWithIdentifier:@"entry" forIndexPath:indexPath];
    [cell configureWithEntry:self.items[indexPath.row]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    EntryDetailViewController *detail = [[EntryDetailViewController alloc] initWithEntry:self.items[indexPath.row]];
    [self.navigationController pushViewController:detail animated:YES];
}

@end

#pragma mark - Detalle

@interface EntryDetailViewController ()
@property (nonatomic, strong) NSDictionary *entry;
@end

@implementation EntryDetailViewController

- (instancetype)initWithEntry:(NSDictionary *)entry {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _entry = entry;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = FormatDate(self.entry[@"fecha"]);
    self.view.backgroundColor = [AppUI background];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                                                           target:self
                                                                                           action:@selector(share)];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
    ]];

    UIImage *img = [[ClaudeBridge shared] imageForEntry:self.entry];
    if (img) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:img];
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.clipsToBounds = YES;
        iv.layer.cornerRadius = 18;
        iv.backgroundColor = [AppUI card];
        CGFloat ratio = img.size.width > 0 ? img.size.height / img.size.width : 0.75;
        [iv.heightAnchor constraintEqualToAnchor:iv.widthAnchor multiplier:ratio].active = YES;
        [stack addArrangedSubview:iv];
        NSString *res = self.entry[@"resolucion"];
        if (res.length) [stack addArrangedSubview:[self smallLabel:[NSString stringWithFormat:@"Foto de los lentes · %@", res]]];
    }

    [stack addArrangedSubview:[self titleLabel:@"Pregunta"]];
    [stack addArrangedSubview:[self bodyLabel:self.entry[@"pregunta"]]];
    [stack addArrangedSubview:[self titleLabel:@"Respuesta"]];
    [stack addArrangedSubview:[self bodyLabel:self.entry[@"respuesta"]]];
    NSString *actions = self.entry[@"acciones"];
    if (actions.length) {
        [stack addArrangedSubview:[self titleLabel:@"Acciones"]];
        [stack addArrangedSubview:[self bodyLabel:actions]];
    }
}

- (UILabel *)titleLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.textColor = [AppUI accent];
    l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    return l;
}

- (UILabel *)bodyLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.textColor = [AppUI textPrimary];
    l.font = [UIFont systemFontOfSize:17];
    l.numberOfLines = 0;
    return l;
}

- (UILabel *)smallLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.textColor = [AppUI textSecondary];
    l.font = [UIFont systemFontOfSize:12];
    return l;
}

- (void)share {
    NSMutableArray *items = [NSMutableArray array];
    NSString *text = [NSString stringWithFormat:@"%@\n\n%@", self.entry[@"pregunta"] ?: @"", self.entry[@"respuesta"] ?: @""];
    [items addObject:text];
    UIImage *img = [[ClaudeBridge shared] imageForEntry:self.entry];
    if (img) [items addObject:img];
    UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    vc.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:vc animated:YES completion:nil];
}

@end
