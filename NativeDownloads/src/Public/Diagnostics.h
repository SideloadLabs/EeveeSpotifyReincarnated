#pragma once
#include <stdbool.h>

// The audio callback reads only an atomic flag. Preferences and notifications
// are handled outside the render thread.
bool SAPDiagnosticsEnabled(void);
void SAPDiagnosticsInitialize(void);
#ifdef SAP_TESTING
void SAPDiagnosticsSetEnabled(bool enabled);
#endif
#ifdef __OBJC__
#import <Foundation/Foundation.h>
FOUNDATION_EXPORT NSNotificationName const SAPDiagnosticsDidChangeNotification;
#endif
