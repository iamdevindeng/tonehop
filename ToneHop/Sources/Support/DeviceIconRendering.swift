import AppKit

/// Symbol availability is a UI concern, never audio capability evidence.
@MainActor
enum DeviceIconRendering {
    private static var symbolAvailability: [String: Bool] = [:]
    #if DEBUG
    static var cachedSymbolCount: Int { symbolAvailability.count }
    #endif

    static func symbolName(for icon: AudioDeviceIcon) -> String {
        let name = icon.symbolName
        let isAvailable: Bool
        if let cached = symbolAvailability[name] {
            isAvailable = cached
        } else {
            let exists = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
            symbolAvailability[name] = exists
            isAvailable = exists
        }
        return isAvailable ? name : AudioDeviceIcon.fallback.symbolName
    }
}
