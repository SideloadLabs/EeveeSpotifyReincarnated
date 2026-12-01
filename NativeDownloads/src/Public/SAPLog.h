#pragma once
#import <Foundation/Foundation.h>
#include <dlfcn.h>

// Pixie's log lines go straight into Eevee's debug log (Settings → Troubleshooting → Export debug log).
// Eevee exports EeveePixieLog; without Eevee (host tests, a standalone build) the line goes to NSLog.
static inline void SAPLog(NSString *format, ...) NS_FORMAT_FUNCTION(1,2);
static inline void SAPLog(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    static void (*sink)(NSString *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sink = (void (*)(NSString *))dlsym(RTLD_DEFAULT, "EeveePixieLog"); });
    if (sink) sink(message); else NSLog(@"%@", message);
}
