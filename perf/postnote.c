// postnote: post a distributed notification (used with Stats --perf-hooks).
//   cc -O2 -framework CoreFoundation -o perf/postnote perf/postnote.c
//   perf/postnote eu.exelban.Stats.perf.togglePopup CPU
#include <CoreFoundation/CoreFoundation.h>
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    CFStringRef name = CFStringCreateWithCString(NULL, argv[1], kCFStringEncodingUTF8);
    CFStringRef object = argc > 2 ? CFStringCreateWithCString(NULL, argv[2], kCFStringEncodingUTF8) : NULL;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(), name, object, NULL, true);
    return 0;
}
