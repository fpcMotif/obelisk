#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

enum { WOKEN = 0, LOOK_CHANGED = 1 };

static int look_pipe[2] = {-1, -1};

static void tell(uint8_t byte) { (void)!write(look_pipe[1], &byte, 1); }

static void look_changed(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info) {
    (void)center;
    (void)observer;
    (void)name;
    (void)object;
    (void)info;
    tell(LOOK_CHANGED);
}

void obelisk_wake(void) { tell(WOKEN); }

uint32_t obelisk_dark(void) {
    static uint32_t known, dark;
    uint8_t bytes[64];
    ssize_t got;
    while (look_pipe[0] >= 0 && (got = read(look_pipe[0], bytes, sizeof bytes)) > 0) {
        if (memchr(bytes, LOOK_CHANGED, (size_t)got) != NULL) known = 0;
    }
    if (known) return dark;
    known = 1;
    CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
    CFPropertyListRef style = CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"), kCFPreferencesCurrentApplication);
    dark = style != NULL && CFGetTypeID(style) == CFStringGetTypeID() && CFStringHasPrefix(style, CFSTR("Dark"));
    if (style != NULL) CFRelease(style);
    return dark;
}

int32_t obelisk_watch_look(void) {
    if (look_pipe[0] >= 0) return look_pipe[0];
    if (pipe(look_pipe) != 0) {
        look_pipe[0] = -1;
        look_pipe[1] = -1;
        return -1;
    }
    for (int i = 0; i < 2; i++) {
        fcntl(look_pipe[i], F_SETFL, O_NONBLOCK);
        fcntl(look_pipe[i], F_SETFD, FD_CLOEXEC);
    }
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDistributedCenter(), look_pipe, look_changed,
        CFSTR("AppleInterfaceThemeChangedNotification"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    return look_pipe[0];
}
