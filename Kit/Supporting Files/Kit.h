//
//  Kit.h
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 05/02/2024
//  Using Swift 5.0
//  Running on macOS 14.3
//
//  Copyright © 2024 Serhiy Mytrovtsiy. All rights reserved.
//

#import <Foundation/Foundation.h>
#include <sys/types.h>

//! Project version number for Kit.
FOUNDATION_EXPORT double KitVersionNumber;

//! Project version string for Kit.
FOUNDATION_EXPORT const unsigned char KitVersionString[];

#import "lldb.h"

#ifdef __cplusplus
extern "C" {
#endif

__attribute__((visibility("default")))
pid_t stats_spawn_pty(
    const char * _Nonnull path,
    char * _Nullable const argv[_Nonnull],
    char * _Nullable const envp[_Nullable],
    int master_fd,
    int slave_fd,
    int devnull_fd
);

#ifdef __cplusplus
}
#endif
