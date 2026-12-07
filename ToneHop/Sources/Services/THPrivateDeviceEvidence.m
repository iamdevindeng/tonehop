#import "THPrivateDeviceEvidence.h"
#import "THPrivateAudioRuntime.h"
#import <objc/message.h>
#import <objc/runtime.h>

static id THDeviceBooleanEvidence(id device, SEL selector) {
    @try {
        if (!THRuntimeTargetMatchesSelector(device, selector, "B16@0:8")) return NSNull.null;
        return @(((BOOL (*)(id, SEL))objc_msgSend)(device, selector));
    } @catch (__unused NSException *exception) { return NSNull.null; }
}

NSDictionary<NSString *, id> *THPrivateDeviceTraits(id device) {
    id features = NSNull.null;
    @try {
        SEL featuresSel = TH_SEL("deviceFeatures");
        if (THRuntimeTargetMatchesSelector(device, featuresSel, "Q16@0:8")) {
            features = @(((NSUInteger (*)(id, SEL))objc_msgSend)(device, featuresSel));
        }
    } @catch (__unused NSException *exception) { }
    id supportsAudio = features == NSNull.null ? NSNull.null : @((BOOL)(([features unsignedIntegerValue] & 1) != 0));
    return @{@"deviceFeatures":features, @"supportsAudio":supportsAudio,
             @"isCached":THDeviceBooleanEvidence(device, TH_SEL("isCached")),
             @"isDeviceDisabled":THDeviceBooleanEvidence(device, TH_SEL("isDeviceDisabled")),
             @"requiresAuthorization":THDeviceBooleanEvidence(device, TH_SEL("requiresAuthorization"))};
}

NSDictionary<NSString *, id> *THPrivateDeviceEligibility(id device) {
    return [THPrivateDeviceTraits(device) dictionaryWithValuesForKeys:
        @[@"supportsAudio", @"isCached", @"isDeviceDisabled", @"requiresAuthorization"]];
}

id THPrivateDeviceIdentifier(id device) {
    @try {
        SEL deviceIDSel = TH_SEL("deviceID");
        if (!THRuntimeTargetMatchesSelector(device, deviceIDSel, "@16@0:8")) return NSNull.null;
        id value = ((id (*)(id, SEL))objc_msgSend)(device, deviceIDSel);
        return [value isKindOfClass:NSString.class] && [value length] ? [value copy] : NSNull.null;
    } @catch (__unused NSException *exception) { return NSNull.null; }
}

static id THDeviceStringEvidence(id device, SEL selector) {
    @try {
        if (!THRuntimeTargetMatchesSelector(device, selector, "@16@0:8")) return NSNull.null;
        id value = ((id (*)(id, SEL))objc_msgSend)(device, selector);
        return [value isKindOfClass:NSString.class] && [value length] ? [value copy] : NSNull.null;
    } @catch (__unused NSException *exception) { return NSNull.null; }
}

NSString *THAudioDeviceSymbolForModelIdentifier(NSString *modelIdentifier, THPrivateAudioRuntime *runtime) {
    @try {
        if (![modelIdentifier isKindOfClass:NSString.class] || !modelIdentifier.length) return nil;
        Class controller = [runtime classNamed:@"MPAVRoutingController"];
        SEL selector = TH_SEL("_symbolNameForModelID:");
        if (!THRuntimeTargetMatchesSelector(controller, selector, "@24@0:8@16")) return nil;
        id value = ((id (*)(id, SEL, id))objc_msgSend)(controller, selector, modelIdentifier);
        return [value isKindOfClass:NSString.class] && [value length] ? [value copy] : nil;
    } @catch (__unused NSException *exception) { return nil; }
}

NSDictionary<NSString *, id> *THPrivateDeviceIconEvidence(id device, THPrivateAudioRuntime *runtime) {
    SEL modelSel = TH_SEL("modelID");
    SEL symbolSel = TH_SEL("routeSymbolName");
    id identifier = THPrivateDeviceIdentifier(device);
    id model = THDeviceStringEvidence(device, modelSel);
    id directSymbol = THDeviceStringEvidence(device, symbolSel);
    id modelReadback = THDeviceStringEvidence(device, modelSel);
    id symbolReadback = THDeviceStringEvidence(device, symbolSel);
    id identifierReadback = THPrivateDeviceIdentifier(device);
    BOOL identityStable = identifier != NSNull.null && [identifier isEqual:identifierReadback];
    BOOL modelStable = model != NSNull.null && [model isEqual:modelReadback];
    BOOL directStable = directSymbol != NSNull.null && [directSymbol isEqual:symbolReadback];
    id symbol = identityStable && directStable ? directSymbol : NSNull.null;
    if (identityStable && symbol == NSNull.null && modelStable)
        symbol = THAudioDeviceSymbolForModelIdentifier(model, runtime) ?: NSNull.null;
    return @{@"identifier":identifier, @"readbackIdentifier":identifierReadback,
             @"readbackStable":@(identityStable), @"modelIdentifier":modelStable ? model : NSNull.null,
             @"symbolName":symbol};
}
