#import "OGFileImport.h"
#import "OGArchive.h"
#import "OGBackup.h"
#import "OGKaringImport.h"
#import "OGListSheet.h"
#import "OGServersSheet.h"
#import "OGTextSheet.h"
#import "OGToast.h"

static const unsigned long long OGFileSizeLimit = 32 * 1024 * 1024;
static const NSUInteger OGFilePasswordLength = 6;

@implementation OGFileImport

+ (NSArray *)roots
{
    return @[@"/var/mobile/Documents", @"/var/mobile/Downloads", @"/var/mobile/Library/Downloads", @"/var/mobile/Media/Downloads", @"/var/mobile/Media/Documents"];
}

+ (BOOL)isReadableFile:(NSString *)name
{
    return [@[@"txt", @"conf", @"json", @"yaml", @"yml", @"ini", @"vpn", @"zip", @"corebackup"] containsObject:[[name pathExtension] lowercaseString]];
}

+ (NSArray *)rowsForDirectory:(NSString *)directory
{
    NSFileManager *manager = [NSFileManager defaultManager];
    NSMutableArray *folders = [NSMutableArray array];
    NSMutableArray *files = [NSMutableArray array];
    NSArray *names = [[manager contentsOfDirectoryAtPath:directory error:NULL] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    for (NSString *name in names)
    {
        NSString *path = [directory stringByAppendingPathComponent:name];
        BOOL folder = NO;
        if ([name hasPrefix:@"."] || ![manager fileExistsAtPath:path isDirectory:&folder] || (!folder && ![self isReadableFile:name]))
            continue;
        OGListRow *row = [OGListRow rowWithIcon:folder ? OGIconMenu : OGIconText title:name action:^
        {
            if (folder)
                [self presentDirectory:path];
            else
                [self openFile:path];
        }];
        row.opensMore = folder;
        [folder ? folders : files addObject:row];
    }
    return [folders arrayByAddingObjectsFromArray:files];
}

+ (void)presentDirectory:(NSString *)directory
{
    NSArray *rows = [self rowsForDirectory:directory];
    [[OGListSheet promptWithTitle:[directory lastPathComponent] message:rows.count == 0 ? OGLocalized(@"Files.Empty") : nil rows:rows] present];
}

+ (void)presentFiles
{
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *root in [self roots])
    {
        BOOL folder = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:root isDirectory:&folder] || !folder)
            continue;
        OGListRow *row = [OGListRow rowWithIcon:OGIconMenu title:[root lastPathComponent] action:^{ [self presentDirectory:root]; }];
        row.detail = root;
        row.opensMore = YES;
        [rows addObject:row];
    }
    [[OGListSheet promptWithTitle:OGLocalized(@"Files.Title") message:OGLocalized(@"Files.Info") rows:rows] present];
}

+ (BOOL)openFile:(NSString *)path
{
    unsigned long long size = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileSize];
    NSError *error = nil;
    NSData *data = size > OGFileSizeLimit ? nil : [NSData dataWithContentsOfFile:path options:0 error:&error];
    if (data.length == 0)
    {
        [OGToast showText:error.localizedDescription ?: OGLocalized(@"Files.Unreadable")];
        return NO;
    }
    if ([OGBackup isBackup:data])
    {
        [self presentRestoring:data];
        return YES;
    }
    if ([OGArchive isArchive:data])
        return [OGKaringImport openArchive:data];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (![OGServersSheet isImportable:text])
    {
        [OGToast showText:OGLocalized(@"VLESS.NothingToImport")];
        return NO;
    }
    OGServersSheet *sheet = [[OGServersSheet alloc] initWithFrame:CGRectZero];
    [sheet present];
    [sheet importPayload:text];
    return YES;
}

+ (void)presentRestoring:(NSData *)data
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Backup.Restore");
    sheet.hint = OGLocalized(@"Backup.RestoreInfo");
    sheet.saved = ^(NSString *password, void (^finish)(NSString *error))
    {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
        {
            NSError *error = nil;
            BOOL restored = [OGBackup restoreData:data password:password error:&error];
            dispatch_async(dispatch_get_main_queue(), ^
            {
                finish(restored ? nil : error.localizedDescription ?: OGLocalized(@"Backup.Damaged"));
                if (restored)
                    [OGToast showText:OGLocalized(@"Backup.Restored")];
            });
        });
    };
    [sheet present];
}

+ (void)presentBackupSaving
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Backup.Save");
    sheet.hint = OGLocalized(@"Backup.SaveInfo");
    sheet.saved = ^(NSString *password, void (^finish)(NSString *error))
    {
        if (password.length < OGFilePasswordLength)
        {
            finish(OGLocalized(@"Backup.ShortPassword"));
            return;
        }
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
        {
            NSError *error = nil;
            NSString *path = [OGBackup saveWithPassword:password error:&error];
            dispatch_async(dispatch_get_main_queue(), ^
            {
                finish(path != nil ? nil : error.localizedDescription ?: OGLocalized(@"Backup.Damaged"));
                if (path != nil)
                    [OGToast showText:[NSString stringWithFormat:OGLocalized(@"Backup.Saved"), path]];
            });
        });
    };
    [sheet present];
}

@end
