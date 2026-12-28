#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <stdint.h>
#include <unistd.h>

static int look_pipe[2] = {-1, -1};

static void look_changed(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info) {
    (void)center;
    (void)observer;
    (void)name;
    (void)object;
    (void)info;
    uint8_t one = 1;
    (void)!write(look_pipe[1], &one, 1);
}

uint32_t obelisk_dark(void) {
    uint8_t sink[64];
    while (look_pipe[0] >= 0 && read(look_pipe[0], sink, sizeof sink) > 0) {
    }
    CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
    CFPropertyListRef style = CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"), kCFPreferencesCurrentApplication);
    uint32_t dark = style != NULL && CFGetTypeID(style) == CFStringGetTypeID() && CFStringHasPrefix(style, CFSTR("Dark"));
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
