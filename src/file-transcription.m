#import "file-transcription.h"
#import <AVFoundation/AVFoundation.h>

#include "tinylid.h"

static NSString *timestamp(long long ms) {
    return [NSString stringWithFormat:@"%02lld:%02lld:%02lld,%03lld",
        ms/3600000, ms/60000%60, ms/1000%60, ms%1000];
}

static NSError *FileError(NSString *message) {
    return [NSError errorWithDomain:@"TinyASR.File" code:1
                            userInfo:@{NSLocalizedDescriptionKey:message}];
}

BOOL TranscribeAudioFile(NSURL *url, const tinyasr_models *model, NSString *language, NSString *terms,
                         atomic_bool *cancelled, void (^progress)(double),
                         NSString **result, NSString **subtitles, NSError **error) {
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
    tinyasr_file *file = NULL;
    NSMutableData *sample = [NSMutableData data];
    NSMutableString *srt = [NSMutableString string];
    NSMutableString *cue = [NSMutableString string];
    __block long long start = 0, end = 0, index = 0;
    void (^flush)(void) = ^{
        if (!cue.length) return;
        [srt appendFormat:@"%lld\n%@ --> %@\n%@\n\n", ++index, timestamp(start), timestamp(end), cue];
        [cue setString:@""];
    };
    if (![language isEqual:@"auto"]) file = tinyasr_file_new(model, language.UTF8String, 4, reason, sizeof(reason));
    if (!file && ![language isEqual:@"auto"]) {
        if (error) *error = FileError(reason[0] ? @(reason) : @"Не удалось начать распознавание.");
        return NO;
    }
    if (file && terms.length) tinyasr_file_set_context(file, terms.UTF8String, NULL, NULL, 0);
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

            done = status == AVAudioConverterOutputStatus_EndOfStream;
            if (!file) {
                [sample appendBytes:out.floatChannelData[0] length:out.frameLength*sizeof(float)];
                if (!done && sample.length < 16000*15*sizeof(float)) continue;
                NSURL *base = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Models"];
                NSData *data = [NSData dataWithContentsOfURL:[base URLByAppendingPathComponent:@"tinylid.bin"]];
                TinylidModel *lid = data.length ? tinylid_load(data.bytes, data.length) : NULL;
                char code[32] = {0};
                int detected = lid ? tinylid_detect(lid, sample.bytes, sample.length/sizeof(float), "ru,en,uk", code, sizeof(code), NULL) : 0;
                if (lid) tinylid_free(lid);
                if (detected == 1) file = tinyasr_file_new(model, code, 4, reason, sizeof(reason));
                if (!file) {
                    failure = FileError(@"Не удалось определить язык. Выберите его вручную.");
                    ok = NO; break;
                }
                if (terms.length) tinyasr_file_set_context(file, terms.UTF8String, NULL, NULL, 0);
                tinyasr_file_push(file, sample.bytes, sample.length/sizeof(float));
                sample = nil;
            } else if (out.frameLength) tinyasr_file_push(file, out.floatChannelData[0], out.frameLength);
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
                    if ([part hasPrefix:@"\n"]) { flush(); continue; }
                    long long a = llround([word[@"start"] doubleValue]*1000);
                    long long b = llround([word[@"end"] doubleValue]*1000);
                    if (cue.length && (a-end > 700 || b-start > 6000 || cue.length+part.length > 78)) flush();
                    if (!cue.length) start = MAX(a,end);
                    else if (![word[@"join"] boolValue]) [cue appendString:cue.length+part.length >= 42 && ![cue containsString:@"\n"] ? @"\n" : @" "];
                    [cue appendString:part];
                    end = MAX(start+1,b);
                    if ([part hasSuffix:@"."] || [part hasSuffix:@"?"] || [part hasSuffix:@"!"]) flush();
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
    if (file) tinyasr_file_free(file);
    flush();
    if (ok && subtitles) *subtitles = [srt copy];
    if (!ok && error) *error = failure;
    if (ok && result) *result = [text copy];
    return ok;
}
