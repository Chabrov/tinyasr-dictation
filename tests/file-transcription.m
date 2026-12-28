#import "../src/file-transcription.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 4) return 2;
        char reason[512] = {0};
        tinyasr_models *model = tinyasr_load_file(argv[1], argv[2], reason, sizeof(reason));
        if (!model) { fprintf(stderr, "Ошибка модели: %s\n", reason); return 1; }
        NSURL *url = [NSURL fileURLWithPath:@(argv[3])];
        __block atomic_bool cancelled = ATOMIC_VAR_INIT(true);
        NSString *result = nil;
        NSError *error = nil;
        BOOL ok = TranscribeAudioFile(url, model, @"en", @"transcription", &cancelled, nil, &result, NULL, &error);
        if (ok || error.code != NSUserCancelledError) { tinyasr_free(model); return 3; }
        atomic_store(&cancelled, false);
        error = nil;
        ok = TranscribeAudioFile([url URLByAppendingPathComponent:@"missing.wav"], model, @"en", @"transcription",
                                 &cancelled, nil, &result, NULL, &error);
        if (ok || !error) { tinyasr_free(model); return 4; }
        error = nil;
        ok = TranscribeAudioFile(url, model, @"invalid-language", nil, &cancelled, nil, &result, NULL, &error);
        if (ok || !error) { tinyasr_free(model); return 8; }
        error = nil;
        ok = TranscribeAudioFile(url, model, @"en", @"transcription", &cancelled, ^(double p) {
            if (p > 0) atomic_store(&cancelled, true);
        }, &result, NULL, &error);
        if (ok || error.code != NSUserCancelledError) { tinyasr_free(model); return 9; }
        atomic_store(&cancelled, false);
        __block double progress = -1;
        error = nil;
        NSString *srt = nil;
        NSString *para = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Models/tinypar.tpar"];
        if (!tinyasr_set_para_file(model, para.fileSystemRepresentation, reason, sizeof(reason))) return 10;
        ok = TranscribeAudioFile(url, model, @"auto", @"transcription", &cancelled, ^(double p) {
            if (p >= progress) progress = p;
        }, &result, &srt, &error);
        tinyasr_free(model);
        if (!ok || !result.length || progress < 1) {
            fprintf(stderr, "Ошибка распознавания: %s\n", error.localizedDescription.UTF8String ?: "нет текста или прогресса");
            return 5;
        }
        if (![srt containsString:@" --> "]) return 11;
        printf("Расшифровка: %s\n", result.UTF8String);
        NSString *destination = [[url URLByDeletingLastPathComponent] path];
        destination = [destination stringByAppendingPathComponent:@"result.txt"];
        if (![result writeToFile:destination atomically:YES encoding:NSUTF8StringEncoding error:&error]) return 6;
        NSString *saved = [NSString stringWithContentsOfFile:destination encoding:NSUTF8StringEncoding error:&error];
        if (![saved isEqualToString:result]) return 7;
        puts("Расшифровка, отмена, обработка ошибки и сохранение проверены.");
    }
    return 0;
}
