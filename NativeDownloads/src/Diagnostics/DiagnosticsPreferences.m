#import "Diagnostics.h"
#include <stdatomic.h>

// Pixie has no diagnostics switch of its own any more. Its detailed logging follows Eevee's
// "Debug logging" setting (key below), and every line goes to Eevee's debug log through SAPLog.
NSNotificationName const SAPDiagnosticsDidChangeNotification=@"SAPDiagnosticsDidChange";
static NSString *const eeveeDebugLoggingKey=@"debugLoggingEnabled";
static atomic_bool enabled;
extern void SAPTraceSetEnabled(bool,const char *) __attribute__((weak_import));
extern void SAPTracePlatformSetActive(bool) __attribute__((weak_import));

static bool eeveeSetting(void) {return [NSUserDefaults.standardUserDefaults boolForKey:eeveeDebugLoggingKey];}
static void apply(bool value,const char *reason) {
    if(atomic_exchange(&enabled,value)==value)return;
    if(SAPTraceSetEnabled)SAPTraceSetEnabled(value,reason);
    if(SAPTracePlatformSetActive)SAPTracePlatformSetActive(value);
    [NSNotificationCenter.defaultCenter postNotificationName:SAPDiagnosticsDidChangeNotification object:nil];
}
bool SAPDiagnosticsEnabled(void) {return atomic_load_explicit(&enabled,memory_order_relaxed);}
void SAPDiagnosticsInitialize(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        static bool last;
        last=eeveeSetting();atomic_store(&enabled,last);
        if(last&&SAPTraceSetEnabled)SAPTraceSetEnabled(true,"eevee_debug_logging_on_at_load");
        if(last&&SAPTracePlatformSetActive)SAPTracePlatformSetActive(true);
        [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note){
            bool value=eeveeSetting();
            if(value==last)return;
            last=value;apply(value,"eevee_debug_logging_changed");
        }];
    });
}
#ifdef SAP_TESTING
void SAPDiagnosticsSetEnabled(bool value) {SAPDiagnosticsInitialize();apply(value,"test");}
#endif
