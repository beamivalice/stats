//
//  lldb.m
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 03/02/2024
//  Using Swift 5.0
//  Running on macOS 14.3
//
//  Copyright © 2024 Serhiy Mytrovtsiy. All rights reserved.
//

#import "lldb.h"

#include <fcntl.h>
#include <signal.h>
#include <string>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <unistd.h>

#import <cache.h>
#import <db.h>
#import <write_batch.h>

using namespace std;

@implementation LLDB {
    leveldb::DB *db;
    leveldb::Cache *blockCache;
}

- (instancetype) init:(NSString *) name {
    self = [super init];
    if (self) {
        self->db = nullptr;
        self->blockCache = nullptr;
        bool status = [self createDB:name];
        if (!status) {
            return nil;
        }
    }
    return self;
}

-(bool)createDB:(NSString *) path {
    leveldb::Options options;
    options.create_if_missing = true;
    options.write_buffer_size = 256 * 1024;
    options.max_open_files = 32;
    self->blockCache = leveldb::NewLRUCache(512 * 1024);
    options.block_cache = self->blockCache;
    options.reuse_logs = true;
    leveldb::Status status = leveldb::DB::Open(options, [path UTF8String], &self->db);
    if (false == status.ok()) {
        delete self->blockCache;
        self->blockCache = nullptr;
        self->db = nullptr;
        NSLog(@"ERROR: Unable to open/create database: %s", status.ToString().c_str());
        return false;
    }
    return true;
}

-(NSArray *)keys:(NSString *)key {
    if (self->db == nullptr || key == nil) {
        return @[];
    }
    leveldb::ReadOptions readOptions;
    readOptions.fill_cache = false;
    leveldb::Iterator *it = db->NewIterator(readOptions);
    leveldb::Slice slice = leveldb::Slice(key.UTF8String);
    NSMutableArray *array = [[NSMutableArray alloc] init];
    
    for (it->Seek(slice); it->Valid() && it->key().starts_with(slice); it->Next()) {
        leveldb::Slice k = it->key();
        NSString *value = [[NSString alloc] initWithBytes:k.data() length:k.size() encoding:NSUTF8StringEncoding];
        if (value != nil) {
            [array addObject:value];
        }
    }
    delete it;
    
    return array;
}

-(bool)insert:(NSString *)key value:(NSString *)value {
    if (self->db == nullptr || key == nil || value == nil) {
        return false;
    }
    leveldb::WriteOptions writeOptions;
    leveldb::Status s = self->db->Put(writeOptions, leveldb::Slice(key.UTF8String), leveldb::Slice(value.UTF8String));
    
    return s.ok();
}

-(bool)insertMany:(NSDictionary<NSString *, NSString *> *)values {
    if (self->db == nullptr) {
        return false;
    }
    if (values.count == 0) {
        return true;
    }
    leveldb::WriteBatch batch;
    for (NSString *key in values) {
        NSString *value = values[key];
        batch.Put(leveldb::Slice(key.UTF8String), leveldb::Slice(value.UTF8String));
    }
    
    leveldb::WriteOptions writeOptions;
    writeOptions.sync = true;
    leveldb::Status s = self->db->Write(writeOptions, &batch);
    return s.ok();
}

-(NSString *)findOne:(NSString *)key {
    if (self->db == nullptr || key == nil) {
        return nil;
    }
    leveldb::ReadOptions readOptions;
    string value;
    leveldb::Status s = self->db->Get(readOptions, leveldb::Slice(key.UTF8String), &value);
    if (!s.ok()) {
        return nil;
    }
    
    NSString *nsstr = [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding];
    
    return [nsstr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

-(NSString *)findLast:(NSString *)prefix {
    if (self->db == nullptr || prefix == nil) {
        return nil;
    }
    leveldb::ReadOptions readOptions;
    leveldb::Iterator *it = db->NewIterator(readOptions);
    leveldb::Slice slice = leveldb::Slice(prefix.UTF8String);
    NSString *value = nil;
    
    for (it->SeekToLast(); it->Valid() && it->key().starts_with(slice);) {
        leveldb::Slice v = it->value();
        value = [[NSString alloc] initWithBytes:v.data() length:v.size() encoding:[NSString defaultCStringEncoding]];
        break;
    }
    delete it;
    
    return value;
}

-(NSArray *)findMany:(NSString *)prefix {
    if (self->db == nullptr || prefix == nil) {
        return @[];
    }
    leveldb::ReadOptions readOptions;
    leveldb::Iterator *it = db->NewIterator(readOptions);
    leveldb::Slice slice = leveldb::Slice(prefix.UTF8String);
    NSMutableArray *array = [[NSMutableArray alloc] init];
    
    for (it->Seek(slice); it->Valid() && it->key().starts_with(slice); it->Next()) {
        leveldb::Slice v = it->value();
        NSString *value = [[NSString alloc] initWithBytes:v.data() length:v.size() encoding:[NSString defaultCStringEncoding]];
        if (value != nil) {
            [array addObject:value];
        }
    }
    delete it;
    
    return array;
}

-(NSDictionary<NSString *, NSString *> *)findRange:(NSString *)prefix from:(NSString *)start to:(NSString *)end {
    if (self->db == nullptr || prefix == nil || start == nil || end == nil) {
        return nil;
    }
    leveldb::ReadOptions readOptions;
    leveldb::Iterator *it = db->NewIterator(readOptions);
    leveldb::Slice prefixSlice = leveldb::Slice(prefix.UTF8String);
    leveldb::Slice endSlice = leveldb::Slice(end.UTF8String);
    NSMutableDictionary *values = [[NSMutableDictionary alloc] init];
    
    for (it->Seek(leveldb::Slice(start.UTF8String)); it->Valid() && it->key().starts_with(prefixSlice) && it->key().compare(endSlice) < 0; it->Next()) {
        leveldb::Slice k = it->key();
        leveldb::Slice v = it->value();
        NSString *key = [[NSString alloc] initWithBytes:k.data() length:k.size() encoding:NSUTF8StringEncoding];
        NSString *value = [[NSString alloc] initWithBytes:v.data() length:v.size() encoding:NSUTF8StringEncoding];
        if (key == nil || value == nil) {
            delete it;
            return nil;
        }
        values[key] = value;
    }
    bool success = it->status().ok();
    delete it;
    
    return success ? values : nil;
}

-(bool)deleteOne:(NSString *)key {
    if (self->db == nullptr || key == nil) {
        return false;
    }
    leveldb::WriteOptions writeOptions;
    leveldb::Status s = self->db->Delete(writeOptions, leveldb::Slice(key.UTF8String));
    
    return s.ok();
}

-(bool)deleteMany:(NSArray*)keys {
    if (self->db == nullptr) {
        return false;
    }
    if ([keys count] == 0) {
        return true;
    }
    leveldb::WriteBatch batch;
    
    for (NSUInteger i = 0; i < [keys count]; i++) {
        NSString *key = [keys objectAtIndex:i];
        leveldb::Slice slice = leveldb::Slice(key.UTF8String);
        batch.Delete(slice);
    }
    
    leveldb::Status s = self->db->Write(leveldb::WriteOptions(), &batch);
    return s.ok();
}

-(bool)deleteBefore:(NSString *)prefix timestamp:(NSString *)timestamp {
    if (self->db == nullptr || prefix == nil || timestamp == nil) {
        return false;
    }
    leveldb::ReadOptions readOptions;
    readOptions.fill_cache = false;
    leveldb::Iterator *it = db->NewIterator(readOptions);
    leveldb::Slice prefixSlice = leveldb::Slice(prefix.UTF8String);
    string cutoff = timestamp.UTF8String;
    leveldb::WriteBatch batch;
    int count = 0;
    
    for (it->Seek(prefixSlice); it->Valid() && it->key().starts_with(prefixSlice); it->Next()) {
        string key = it->key().ToString();
        size_t separator = key.rfind('@');
        if (separator == string::npos || key.substr(separator+1).compare(cutoff) >= 0) {
            continue;
        }
        batch.Delete(it->key());
        count++;
        
        if (count == 512) {
            leveldb::Status s = self->db->Write(leveldb::WriteOptions(), &batch);
            if (!s.ok()) {
                delete it;
                return false;
            }
            batch.Clear();
            count = 0;
        }
    }
    bool success = it->status().ok();
    delete it;
    if (!success) {
        return false;
    }
    
    return count == 0 || self->db->Write(leveldb::WriteOptions(), &batch).ok();
}

-(void)close {
    if (self->db != nullptr) {
        delete self->db;
        self->db = nullptr;
    }
    if (self->blockCache != nullptr) {
        delete self->blockCache;
        self->blockCache = nullptr;
    }
}

-(void)dealloc {
    [self close];
}

@end

extern "C" __attribute__((visibility("default")))
pid_t stats_spawn_pty(
    const char *path,
    char *const argv[],
    char *const envp[],
    int master_fd,
    int slave_fd,
    int devnull_fd
) {
    if (path == nullptr || argv == nullptr || slave_fd < 0) {
        return -1;
    }

    int maxfd = 1024;
    struct rlimit rl;
    if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY) {
        int lim = (int)rl.rlim_cur;
        if (lim > 0 && lim < 4096) {
            maxfd = lim;
        } else if (lim >= 4096) {
            maxfd = 4096;
        }
    }
    if (master_fd >= maxfd) { maxfd = master_fd + 1; }
    if (slave_fd >= maxfd) { maxfd = slave_fd + 1; }
    if (devnull_fd >= maxfd) { maxfd = devnull_fd + 1; }

    pid_t pid = fork();
    if (pid != 0) {
        return pid;
    }

    // Strictly async-signal-safe POSIX syscalls only between fork() and execve().
    // Become session leader and acquire slave_fd as the controlling terminal so
    // closing master_fd (including on parent SIGTERM/SIGKILL) sends SIGHUP.
    (void)setsid();
    (void)ioctl(slave_fd, TIOCSCTTY, 0);

    if (slave_fd != STDIN_FILENO) {
        (void)dup2(slave_fd, STDIN_FILENO);
    }
    if (slave_fd != STDOUT_FILENO) {
        (void)dup2(slave_fd, STDOUT_FILENO);
    }
    if (devnull_fd >= 0) {
        if (devnull_fd != STDERR_FILENO) {
            (void)dup2(devnull_fd, STDERR_FILENO);
        }
    } else {
        int dn = open("/dev/null", O_WRONLY);
        if (dn >= 0) {
            if (dn != STDERR_FILENO) {
                (void)dup2(dn, STDERR_FILENO);
                (void)close(dn);
            }
        }
    }

    if (master_fd > STDERR_FILENO) {
        (void)close(master_fd);
    }
    if (slave_fd > STDERR_FILENO) {
        (void)close(slave_fd);
    }
    if (devnull_fd > STDERR_FILENO) {
        (void)close(devnull_fd);
    }
    for (int fd = 3; fd < maxfd; fd++) {
        (void)close(fd);
    }

    sigset_t empty_mask;
    sigemptyset(&empty_mask);
    (void)sigprocmask(SIG_SETMASK, &empty_mask, nullptr);

    signal(SIGHUP, SIG_DFL);
    signal(SIGTERM, SIG_DFL);
    signal(SIGINT, SIG_DFL);
    signal(SIGPIPE, SIG_DFL);

    if (envp != nullptr) {
        execve(path, argv, envp);
    } else {
        execv(path, argv);
    }
    _exit(127);
}
