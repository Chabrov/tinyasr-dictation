#import "file-transcription.h"
#import <AVFoundation/AVFoundation.h>

static NSError *FileError(NSString *message) {
    return [NSError errorWithDomain:@"TinyASR.File" code:1
                            userInfo:@{NSLocalizedDescriptionKey:message}];
}

BOOL TranscribeAudioFile(NSURL *url, const tinyasr_models *model, NSString *language, NSString *terms,
                         atomic_bool *cancelled, void (^progress)(double),
                         NSString **result, NSError **error) {
    if (result) *result = nil;
    NSError *readError = nil;
    AVAudioFile *audio = [[AVAudioFile alloc] initForReading:url
        commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&readError];
    if (!audio || audio.length <= 0) {
        if (error) *error = readError ?: FileError(@"Аудиофайл пуст или не поддерживается.");
        return NO;
    }
    AVAudioFormat *output = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:16000 channels:1];
    AVAudioConverter *converter = [[AVAudioConverter alloc] initFromFormat:audio.processingFormat toFormat:output];
    if (!converter) {
        if (error) *error = FileError(@"Не удалось преобразовать формат аудио.");
        return NO;
    }
    converter.downmix = YES;
    char reason[512] = {0};
    tinyasr_file *file = tinyasr_file_new(model, language.UTF8String, 4, reason, sizeof(reason));
    if (!file) {
        if (error) *error = FileError(reason[0] ? @(reason) : @"Не удалось начать распознавание.");
        return NO;
    }
    if (terms.length) tinyasr_file_set_context(file, terms.UTF8String, NULL, NULL, 0);
    NSMutableString *text = [NSMutableString string];
    BOOL ok = YES, done = NO;
    NSError *failure = nil;
    int lastPercent = -1;
    while (!done) {
        @autoreleasepool {
            if (cancelled && atomic_load(cancelled)) {
                failure = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
                ok = NO; break;
            }
            AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:output frameCapacity:4096];
            __block NSError *inputError = nil;
            __block AVAudioPCMBuffer *input = nil;
            NSError *conversionError = nil;
            AVAudioConverterOutputStatus status = [converter convertToBuffer:out error:&conversionError
                withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount requested, AVAudioConverterInputStatus *state) {
                    if (inputError) { *state = AVAudioConverterInputStatus_NoDataNow; return nil; }
                    if (audio.framePosition >= audio.length) { *state = AVAudioConverterInputStatus_EndOfStream; return nil; }
                    AVAudioFrameCount count = (AVAudioFrameCount)MIN((AVAudioPacketCount)8192, MAX((AVAudioPacketCount)1, requested));
                    input = [[AVAudioPCMBuffer alloc] initWithPCMFormat:audio.processingFormat frameCapacity:count];
                    if (!input || ![audio readIntoBuffer:input frameCount:count error:&inputError] || !input.frameLength) {
                        if (!inputError) inputError = FileError(@"Не удалось прочитать аудиофайл.");
                        *state = AVAudioConverterInputStatus_NoDataNow; return nil;
                    }
                    *state = AVAudioConverterInputStatus_HaveData; return input;
                }];
            if (inputError || status == AVAudioConverterOutputStatus_Error) {
                failure = inputError ?: conversionError ?: FileError(@"Ошибка преобразования аудио.");
                ok = NO; break;
            }
            if (out.frameLength) tinyasr_file_push(file, out.floatChannelData[0], out.frameLength);
            done = status == AVAudioConverterOutputStatus_EndOfStream;
            if (done) tinyasr_file_finish(file);
            const char *json;
            while ((json = tinyasr_file_next(file))) {
                if (cancelled && atomic_load(cancelled)) {
                    failure = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
                    ok = NO; break;
                }
                id words = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:NULL];
                if (![words isKindOfClass:NSArray.class]) {
                    failure = FileError(@"Движок вернул некорректный результат.");
                    ok = NO; break;
                }
                for (id word in words) {
                    if (![word isKindOfClass:NSDictionary.class]) continue;
                    NSString *part = word[@"text"];
                    if (![part isKindOfClass:NSString.class] || !part.length) continue;
                    if (text.length && ![word[@"join"] boolValue] && ![part hasPrefix:@"\n"]) [text appendString:@" "];
                    [text appendString:part];
                }
            }
            if (!ok) break;
            int percent = (int)MIN(100.0, 100.0 * (double)audio.framePosition / (double)audio.length);
            if (progress && percent != lastPercent) { lastPercent = percent; progress(percent / 100.0); }
            if (status == AVAudioConverterOutputStatus_InputRanDry && !out.frameLength) {
                failure = FileError(@"Преобразование аудио остановилось.");
                ok = NO; break;
            }
        }
    }
    tinyasr_file_free(file);
    if (!ok && error) *error = failure;
    if (ok && result) *result = [text copy];
    return ok;
}
