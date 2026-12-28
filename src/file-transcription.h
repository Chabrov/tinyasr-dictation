#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include "tinyasr.h"

// Вызывается на рабочей очереди. Модель должна оставаться загруженной до возврата.
BOOL TranscribeAudioFile(NSURL *url, const tinyasr_models *model, NSString *language, NSString *terms,
                         atomic_bool *cancelled, void (^progress)(double),
                         NSString **result, NSString **subtitles, NSError **error);
