#import "THPrivateAudioRuntime.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <string.h>
#import <unistd.h>

typedef SInt32 (*THRuntimeCopyProperty)(CFTypeRef, CFStringRef, CFAllocatorRef, CFTypeRef *);

typedef struct {
    Class cls;
    SEL selector;
    const char *encoding;
    BOOL matches;
} THSelectorEncodingEntry;

enum { THSelectorCacheCapacity = 512 };
static os_unfair_lock sSelectorCacheLock = OS_UNFAIR_LOCK_INIT;
static THSelectorEncodingEntry sSelectorCache[THSelectorCacheCapacity];

BOOL THRuntimeClassMatchesInstanceSelector(Class cls, SEL selector, const char *encoding) {
    if (!cls || !selector || !encoding) return NO;
    uintptr_t hash = (((uintptr_t)cls >> 4) ^ ((uintptr_t)sel_getName(selector) >> 4) ^ ((uintptr_t)encoding[0] * 131u)) & (THSelectorCacheCapacity - 1);
    os_unfair_lock_lock(&sSelectorCacheLock);
    for (NSUInteger probe = 0; probe < 16; probe++) {
        NSUInteger index = (hash + probe) & (THSelectorCacheCapacity - 1);
        THSelectorEncodingEntry *entry = &sSelectorCache[index];
        if (!entry->cls) break;
        if (entry->cls == cls && entry->selector == selector &&
            (entry->encoding == encoding || strcmp(entry->encoding, encoding) == 0)) {
            BOOL matches = entry->matches;
            os_unfair_lock_unlock(&sSelectorCacheLock);
            return matches;
        }
    }
    os_unfair_lock_unlock(&sSelectorCacheLock);

    Method method = class_getInstanceMethod(cls, selector);
    const char *actual = method ? method_getTypeEncoding(method) : NULL;
    BOOL matches = actual && strcmp(actual, encoding) == 0;

    os_unfair_lock_lock(&sSelectorCacheLock);
    for (NSUInteger probe = 0; probe < 16; probe++) {
        NSUInteger index = (hash + probe) & (THSelectorCacheCapacity - 1);
        THSelectorEncodingEntry *entry = &sSelectorCache[index];
        if (!entry->cls) {
            entry->cls = cls;
            entry->selector = selector;
            // All encoding arguments are compile-time string literals, so their
            // addresses remain valid for process lifetime.
            entry->encoding = encoding;
            entry->matches = matches;
            break;
        }
        if (entry->cls == cls && entry->selector == selector &&
            (entry->encoding == encoding || strcmp(entry->encoding, encoding) == 0)) {
            break;
        }
    }
    os_unfair_lock_unlock(&sSelectorCacheLock);
    return matches;
}

BOOL THRuntimeTargetMatchesSelector(id target, SEL selector, const char *encoding) {
    return target ? THRuntimeClassMatchesInstanceSelector(object_getClass(target), selector, encoding) : NO;
}

BOOL THPerformAudioMutation(THAudioMutationGate gate, void (^operation)(void)) {
    __block NSException *failure = nil;
    BOOL submitted = gate(^{
        @try { operation(); }
        @catch (NSException *exception) { failure = exception; }
    });
    if (failure) @throw failure;
    return submitted;
}

@implementation THPrivateAudioRuntime {
    CFStringRef (^_keyResolver)(const char *);
    CFStringRef (^_coreMediaKeyResolver)(const char *);
    NSString *(^_symbolResolver)(const void *);
    Class (^_classResolver)(NSString *);
    NSTimeInterval (^_uptime)(void);
    void (^_pump)(NSTimeInterval, useconds_t);
    BOOL _cachesLookups;
    os_unfair_lock _cacheLock;
    NSMutableDictionary<NSString *, id> *_keyCache;
    NSMutableDictionary<NSString *, id> *_coreMediaKeyCache;
    NSMutableDictionary<NSValue *, NSString *> *_symbolCache;
    NSMutableDictionary<NSString *, id> *_classCache;
    NSMutableDictionary<NSValue *, NSNumber *> *_copyPropertyVerifiedCache;
    CFTypeID _contextTypeID, _endpointTypeID, _streamTypeID, _managerTypeID;
}
+ (instancetype)systemRuntime {
    static THPrivateAudioRuntime *runtime;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Handles and exported-key addresses remain valid for process lifetime.
        void *core = dlopen("/System/Library/Frameworks/CoreMedia.framework/CoreMedia", RTLD_LAZY | RTLD_LOCAL);
        void *experience = dlopen("/System/Library/PrivateFrameworks/MediaExperience.framework/MediaExperience", RTLD_LAZY | RTLD_LOCAL);
        void *sender = dlopen("/System/Library/PrivateFrameworks/AirPlaySender.framework/AirPlaySender", RTLD_LAZY | RTLD_LOCAL);
        void *routing = dlopen("/System/Library/Frameworks/AVRouting.framework/AVRouting", RTLD_LAZY | RTLD_LOCAL);
        // Optional, read-only system model-to-symbol mapping. Its absence does
        // not affect discovery, route health, or any write capability.
        dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY | RTLD_LOCAL);
        THPrivateAudioFunctions functions = {0};
#define TH_LOAD(field, handle, symbol) functions.field = handle ? dlsym(handle, symbol) : NULL
        TH_LOAD(copyContext, experience, "FigRoutingContextRemoteCopySystemAudioContext");
        TH_LOAD(copyManager, core, "FigEndpointManagerRemoteCopyAirPlayManager");
        TH_LOAD(getVTable, core, "CMBaseObjectGetVTable");
        TH_LOAD(contextType, experience, "FigRoutingContextGetTypeID");
        TH_LOAD(endpointType, core, "FigEndpointGetTypeID");
        TH_LOAD(streamType, core, "FigEndpointStreamGetTypeID");
        TH_LOAD(managerType, core, "FigEndpointManagerGetTypeID");
        TH_LOAD(copyArray, core, "CMBaseObjectCopyCFArrayProperty");
        TH_LOAD(copyString, core, "CMBaseObjectCopyCFStringProperty");
        TH_LOAD(copyNumber, core, "CMBaseObjectCopyCFNumberProperty");
        TH_LOAD(getBoolean, core, "CMBaseObjectGetBooleanProperty");
#undef TH_LOAD
        functions.halRead = AudioObjectGetPropertyData;
        functions.halSize = AudioObjectGetPropertyDataSize;
        functions.halSettable = AudioObjectIsPropertySettable;
        functions.halWrite = AudioObjectSetPropertyData;
        runtime = [[self alloc] initWithFunctions:functions keyResolver:^CFStringRef(const char *name) {
            CFStringRef *p = core ? dlsym(core, name) : NULL;
            if (!p && experience) p = dlsym(experience, name);
            if (!p && sender) p = dlsym(sender, name);
            return p && *p && CFGetTypeID(*p) == CFStringGetTypeID() ? *p : NULL;
        } coreMediaKeyResolver:^CFStringRef(const char *name) {
            CFStringRef *p = core ? dlsym(core, name) : NULL;
            return p && *p && CFGetTypeID(*p) == CFStringGetTypeID() ? *p : NULL;
        } symbolName:^NSString *(const void *function) {
            Dl_info info = {0};
            return function && dladdr(function, &info) && info.dli_sname ? @(info.dli_sname) : @"";
        } classResolver:^Class(NSString *name) { return NSClassFromString(name); }
        avRoutingAvailable:routing != NULL uptime:^{ return NSProcessInfo.processInfo.systemUptime; }
        pump:^(NSTimeInterval seconds, useconds_t microseconds) {
            if (seconds > 0) CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, true);
            if (microseconds) usleep(microseconds);
        } cachesLookups:YES];
    });
    return runtime;
}
- (instancetype)initWithFunctions:(THPrivateAudioFunctions)functions
                     keyResolver:(CFStringRef (^)(const char *))keyResolver
            coreMediaKeyResolver:(CFStringRef (^)(const char *))coreMediaKeyResolver
                      symbolName:(NSString *(^)(const void *))symbolName
                   classResolver:(Class (^)(NSString *))classResolver
              avRoutingAvailable:(BOOL)avRoutingAvailable
                          uptime:(NSTimeInterval (^)(void))uptime
                            pump:(void (^)(NSTimeInterval, useconds_t))pump {
    return [self initWithFunctions:functions keyResolver:keyResolver coreMediaKeyResolver:coreMediaKeyResolver
                        symbolName:symbolName classResolver:classResolver avRoutingAvailable:avRoutingAvailable
                            uptime:uptime pump:pump cachesLookups:NO];
}
- (instancetype)initWithFunctions:(THPrivateAudioFunctions)functions
                     keyResolver:(CFStringRef (^)(const char *))keyResolver
            coreMediaKeyResolver:(CFStringRef (^)(const char *))coreMediaKeyResolver
                      symbolName:(NSString *(^)(const void *))symbolName
                   classResolver:(Class (^)(NSString *))classResolver
              avRoutingAvailable:(BOOL)avRoutingAvailable
                          uptime:(NSTimeInterval (^)(void))uptime
                            pump:(void (^)(NSTimeInterval, useconds_t))pump
                   cachesLookups:(BOOL)cachesLookups {
    if ((self = [super init])) {
        _functions = functions; _keyResolver = [keyResolver copy]; _coreMediaKeyResolver = [coreMediaKeyResolver copy]; _symbolResolver = [symbolName copy];
        _classResolver = [classResolver copy]; _avRoutingAvailable = avRoutingAvailable;
        _uptime = [uptime copy]; _pump = [pump copy];
        _cachesLookups = cachesLookups;
        _cacheLock = OS_UNFAIR_LOCK_INIT;
        if (cachesLookups) {
            _keyCache = [NSMutableDictionary dictionary];
            _coreMediaKeyCache = [NSMutableDictionary dictionary];
            _symbolCache = [NSMutableDictionary dictionary];
            _classCache = [NSMutableDictionary dictionary];
            _copyPropertyVerifiedCache = [NSMutableDictionary dictionary];
            _contextTypeID = functions.contextType ? functions.contextType() : 0;
            _endpointTypeID = functions.endpointType ? functions.endpointType() : 0;
            _streamTypeID = functions.streamType ? functions.streamType() : 0;
            _managerTypeID = functions.managerType ? functions.managerType() : 0;
        }
    }
    return self;
}
- (SInt32)copyContext:(CFAllocatorRef)allocator options:(CFDictionaryRef)options output:(CFTypeRef *)output { return _functions.copyContext(allocator, options, output); }
- (SInt32)copyManager:(CFTypeRef *)output { return _functions.copyManager(output); }
- (OSStatus)halRead:(AudioObjectID)object address:(const AudioObjectPropertyAddress *)address qualifierSize:(UInt32)qualifierSize qualifier:(const void *)qualifier size:(UInt32 *)size output:(void *)output { return _functions.halRead(object, address, qualifierSize, qualifier, size, output); }
- (OSStatus)halSize:(AudioObjectID)object address:(const AudioObjectPropertyAddress *)address qualifierSize:(UInt32)qualifierSize qualifier:(const void *)qualifier size:(UInt32 *)size { return _functions.halSize(object, address, qualifierSize, qualifier, size); }
- (OSStatus)halSettable:(AudioObjectID)object address:(const AudioObjectPropertyAddress *)address value:(Boolean *)value { return _functions.halSettable(object, address, value); }
- (OSStatus)halWrite:(AudioObjectID)object address:(const AudioObjectPropertyAddress *)address qualifierSize:(UInt32)qualifierSize qualifier:(const void *)qualifier size:(UInt32)size value:(const void *)value { return _functions.halWrite(object, address, qualifierSize, qualifier, size, value); }
- (CFStringRef)key:(const char *)name {
    if (!name) return NULL;
    if (!_cachesLookups) return _keyResolver(name);
    NSString *lookup = @(name);
    os_unfair_lock_lock(&_cacheLock);
    id cached = _keyCache[lookup];
    os_unfair_lock_unlock(&_cacheLock);
    if (cached) return cached == NSNull.null ? NULL : (__bridge CFStringRef)cached;
    CFStringRef resolved = _keyResolver(name);
    os_unfair_lock_lock(&_cacheLock);
    _keyCache[lookup] = resolved ? (__bridge id)resolved : NSNull.null;
    os_unfair_lock_unlock(&_cacheLock);
    return resolved;
}
- (CFStringRef)coreMediaKey:(const char *)name {
    if (!name) return NULL;
    if (!_cachesLookups) return _coreMediaKeyResolver(name);
    NSString *lookup = @(name);
    os_unfair_lock_lock(&_cacheLock);
    id cached = _coreMediaKeyCache[lookup];
    os_unfair_lock_unlock(&_cacheLock);
    if (cached) return cached == NSNull.null ? NULL : (__bridge CFStringRef)cached;
    CFStringRef resolved = _coreMediaKeyResolver(name);
    os_unfair_lock_lock(&_cacheLock);
    _coreMediaKeyCache[lookup] = resolved ? (__bridge id)resolved : NSNull.null;
    os_unfair_lock_unlock(&_cacheLock);
    return resolved;
}
- (NSString *)symbolName:(const void *)function {
    if (!function) return @"";
    if (!_cachesLookups) return _symbolResolver(function);
    NSValue *pointerKey = [NSValue valueWithPointer:function];
    os_unfair_lock_lock(&_cacheLock);
    NSString *cached = _symbolCache[pointerKey];
    os_unfair_lock_unlock(&_cacheLock);
    if (cached) return cached;
    NSString *resolved = [_symbolResolver(function) copy] ?: @"";
    os_unfair_lock_lock(&_cacheLock);
    _symbolCache[pointerKey] = resolved;
    os_unfair_lock_unlock(&_cacheLock);
    return resolved;
}
- (Class)classNamed:(NSString *)name {
    if (!name) return Nil;
    if (!_cachesLookups) return _classResolver(name);
    os_unfair_lock_lock(&_cacheLock);
    id cached = _classCache[name];
    os_unfair_lock_unlock(&_cacheLock);
    if (cached) return cached == NSNull.null ? Nil : (Class)cached;
    Class resolved = _classResolver(name);
    os_unfair_lock_lock(&_cacheLock);
    _classCache[name] = resolved ? (id)resolved : NSNull.null;
    os_unfair_lock_unlock(&_cacheLock);
    return resolved;
}
- (BOOL)isVerifiedCopyPropertyFunction:(THRuntimeCopyProperty)copy {
    if (!copy) return NO;
    if (!_cachesLookups) return [[self symbolName:copy] hasSuffix:@"CopyProperty"];
    NSValue *pointerKey = [NSValue valueWithPointer:(const void *)copy];
    os_unfair_lock_lock(&_cacheLock);
    NSNumber *cached = _copyPropertyVerifiedCache[pointerKey];
    os_unfair_lock_unlock(&_cacheLock);
    if (cached) return cached.boolValue;
    BOOL verified = [[self symbolName:copy] hasSuffix:@"CopyProperty"];
    os_unfair_lock_lock(&_cacheLock);
    _copyPropertyVerifiedCache[pointerKey] = @(verified);
    os_unfair_lock_unlock(&_cacheLock);
    return verified;
}
- (NSTimeInterval)uptime { return _uptime(); }
- (void)pumpFor:(NSTimeInterval)seconds sleepMicroseconds:(useconds_t)microseconds { _pump(seconds, microseconds); }
- (id)readProperty:(CFTypeRef)object name:(const char *)name diagnostics:(NSMutableDictionary *)diagnostics recordSuccess:(BOOL)recordSuccess {
    if (!object || !_functions.getVTable) return nil;
    CFTypeID type = CFGetTypeID(object);
    BOOL supported;
    if (_cachesLookups) {
        supported = (_contextTypeID && type == _contextTypeID) ||
            (_endpointTypeID && type == _endpointTypeID) ||
            (_streamTypeID && type == _streamTypeID) ||
            (_managerTypeID && type == _managerTypeID);
    } else {
        supported = (_functions.contextType && type == _functions.contextType()) ||
            (_functions.endpointType && type == _functions.endpointType()) ||
            (_functions.streamType && type == _functions.streamType()) ||
            (_functions.managerType && type == _functions.managerType());
    }
    if (!supported) return nil;
    CFStringRef key = [self key:name];
    const void * const *table = _functions.getVTable(object);
    const void * const *base = table ? table[1] : NULL;
    THRuntimeCopyProperty copy = base ? (THRuntimeCopyProperty)base[6] : NULL;
    if (!key || !copy || ![self isVerifiedCopyPropertyFunction:copy]) {
        diagnostics[@(name)] = @"unsupportedPropertyABI"; return nil;
    }
    CFTypeRef value = NULL;
    @try {
        SInt32 status = copy(object, key, kCFAllocatorDefault, &value);
        if (recordSuccess || status) diagnostics[@(name)] = @(status);
        if (status) return nil;
        id result = value ? CFBridgingRelease(value) : nil;
        value = NULL;
        return result;
    } @finally {
        // Copy may populate its out parameter before throwing. ARC exception
        // cleanup cannot release a CF reference whose ownership was not moved.
        if (value) CFRelease(value);
    }
}
- (NSString *)halString:(AudioObjectID)object selector:(AudioObjectPropertySelector)selector {
    AudioObjectPropertyAddress address = {selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef value = NULL; UInt32 size = sizeof(value);
    @try {
        OSStatus status = [self halRead:object address:&address qualifierSize:0 qualifier:NULL size:&size output:&value];
        if (status || size != sizeof(value) || !value || CFGetTypeID(value) != CFStringGetTypeID()) return nil;
        NSString *result = CFBridgingRelease(value);
        value = NULL;
        return result;
    } @finally {
        if (value) CFRelease(value);
    }
}
- (BOOL)halScalar:(AudioObjectID)object selector:(AudioObjectPropertySelector)selector value:(UInt32 *)value {
    AudioObjectPropertyAddress address = {selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 size = sizeof(*value);
    return [self halRead:object address:&address qualifierSize:0 qualifier:NULL size:&size output:value] == noErr && size == sizeof(*value);
}
@end
