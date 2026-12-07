#if DEBUG
import Foundation
import OSLog

/// Automated Tier-2 real-machine behavioral verifier (Debug-only).
/// Runs inside the actual compiled ToneHop.app against live audiomxd,
/// AirPlayXPCHelper, and CoreAudio without touching Release builds.
@MainActor
enum LiveAcceptanceVerifier {
    private static func makeWriter(outputURL: URL) -> FileHandle? {
        guard outputURL.path.hasPrefix("/"),
              !FileManager.default.fileExists(atPath: outputURL.path),
              FileManager.default.createFile(atPath: outputURL.path, contents: nil),
              let file = try? FileHandle(forWritingTo: outputURL) else { return nil }
        return file
    }

    private static func appendRecord(_ file: FileHandle, store: AudioStore, phase: String, result: String,
                                     extra: [String: Any] = [:]) {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let devices = (try? JSONEncoder().encode(store.devices))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        var row: [String: Any] = [
            "at": timestamp.string(from: Date()),
            "pid": ProcessInfo.processInfo.processIdentifier,
            "phase": phase,
            "result": result,
            "wantsDiscoveryActive": store.wantsDiscoveryActive,
            "currentDeviceID": store.currentDeviceID as Any? ?? NSNull(),
            "isSwitching": store.isSwitching,
            "feedback": store.feedback,
            "warning": store.catalogWarning as Any? ?? NSNull(),
            "devices": devices,
            "privateDiagnostics": store.lastRouteSnapshot?.diagnostics ?? "not sampled",
        ]
        for (key, value) in extra { row[key] = value }
        if var encoded = try? JSONSerialization.data(withJSONObject: row, options: .sortedKeys) {
            encoded.append(0x0A)
            try? file.write(contentsOf: encoded)
        }
    }

    private static func matchingAirPlayReceiver(in store: AudioStore, filter: String?) -> AudioDevice? {
        store.devices.first { device in
            guard case .privateRoute = device.backend, device.transport == .airplay else { return false }
            guard let filter, !filter.isEmpty else { return true }
            return device.name.localizedCaseInsensitiveContains(filter)
                || device.id.localizedCaseInsensitiveContains(filter)
        }
    }

    private static func matchingSpeaker(in store: AudioStore) -> AudioDevice? {
        store.devices.first { device in
            guard case .coreAudio = device.backend, device.transport == .speaker, device.isAvailable else { return false }
            return true
        }
    }

    private static func waitUntil(timeout: Duration, interval: Duration = .milliseconds(200),
                                  _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if condition() { return true }
            do { try await Task.sleep(for: interval) } catch { return false }
        }
        return condition()
    }

    /// Zero audio writes: verifies cold-launch paused -> panel open discovery ->
    /// panel close pause (audiomxd hysteresis) -> same-PID panel reopen re-discovery.
    static func runDiscoveryLifecycle(store: AudioStore, outputURL: URL, receiverFilter: String?) async {
        guard let file = makeWriter(outputURL: outputURL) else { return }
        defer { try? file.close() }

        appendRecord(file, store: store, phase: "cold-launch-start", result: "observing")
        do { try await Task.sleep(for: .seconds(4)) } catch {
            appendRecord(file, store: store, phase: "finish", result: "cancelled")
            return
        }
        guard !store.wantsDiscoveryActive else {
            appendRecord(file, store: store, phase: "finish", result: "failed-discovery-active-at-cold-launch")
            return
        }
        appendRecord(file, store: store, phase: "cold-launch-paused", result: "ok")

        store.setPanelVisible(true)
        store.refresh()
        var discovered: AudioDevice?
        let foundFirst = await waitUntil(timeout: .seconds(10)) {
            if let receiver = matchingAirPlayReceiver(in: store, filter: receiverFilter),
               let target = receiver.representedIdentity,
               store.discoveryInventory.presence(of: target) == .found {
                discovered = receiver
                return true
            }
            return false
        }
        guard foundFirst, let firstReceiver = discovered else {
            store.setPanelVisible(false)
            appendRecord(file, store: store, phase: "finish", result: "failed-no-airplay-receiver-discovered")
            return
        }
        appendRecord(file, store: store, phase: "first-open-discover", result: "found", extra: [
            "receiverID": firstReceiver.id, "receiverName": firstReceiver.name,
            "isAvailable": firstReceiver.isAvailable,
        ])

        store.setPanelVisible(false)
        appendRecord(file, store: store, phase: "pause-requested", result: "waiting-hysteresis")
        do { try await Task.sleep(for: .seconds(9)) } catch {
            appendRecord(file, store: store, phase: "finish", result: "cancelled")
            return
        }
        guard !store.wantsDiscoveryActive else {
            appendRecord(file, store: store, phase: "finish", result: "failed-discovery-still-active-after-close")
            return
        }
        appendRecord(file, store: store, phase: "pause-after-close", result: "ok")

        store.setPanelVisible(true)
        store.refresh()
        let rediscovered = await waitUntil(timeout: .seconds(10)) {
            guard let receiver = store.devices.first(where: { $0.id == firstReceiver.id }),
                  let target = receiver.representedIdentity else { return false }
            return store.discoveryInventory.presence(of: target) == .found
        }
        store.setPanelVisible(false)
        guard rediscovered else {
            appendRecord(file, store: store, phase: "finish", result: "failed-receiver-not-rediscovered-after-pause", extra: [
                "receiverID": firstReceiver.id,
            ])
            return
        }
        appendRecord(file, store: store, phase: "reopen-rediscover", result: "found", extra: [
            "receiverID": firstReceiver.id, "receiverName": firstReceiver.name,
        ])
        appendRecord(file, store: store, phase: "finish", result: "passed")
    }

    /// Real end-to-end switching acceptance (zero audio playback):
    /// AirPlay -> pause 8s -> Speaker (via shortcut while paused) -> pause 8s (triggers APEndpoint dissociation)
    /// -> AirPlay AGAIN (shortcut wake) -> Speaker -> pause 8s -> AirPlay AGAIN (panel open click) -> restore Speaker.
    static func runAutoRoundTrip(store: AudioStore, outputURL: URL, receiverFilter: String?) async {
        guard let file = makeWriter(outputURL: outputURL) else { return }
        defer { try? file.close() }

        func switchToDevice(_ device: AudioDevice, label: String) async -> Bool {
            store.select(device)
            appendRecord(file, store: store, phase: "\(label)-submitted", result: "waiting", extra: ["targetID": device.id])
            let settled = await waitUntil(timeout: .seconds(25)) { !store.isSwitching }
            let ok = settled && store.currentDeviceID == device.id && store.feedbackKind == .success
            appendRecord(file, store: store, phase: label, result: ok ? "success" : "failed", extra: ["targetID": device.id])
            return ok
        }

        func switchToTarget(_ target: AudioTargetIdentity, expectedDeviceID: String, label: String) async -> Bool {
            let request = AudioSelectionRequest(origin: .shortcut(bindingID: UUID()))
            var outcome: AudioSelectionOutcome?
            let previous = store.onSelectionResult
            store.onSelectionResult = { result in
                previous?(result)
                if result.request.id == request.id {
                    outcome = result.outcome
                }
            }
            defer { store.onSelectionResult = previous }
            store.select(target: target, request: request)
            appendRecord(file, store: store, phase: "\(label)-submitted", result: "waiting", extra: ["targetID": expectedDeviceID])
            let settled = await waitUntil(timeout: .seconds(25)) { !store.isSwitching && outcome != nil }
            let ok = settled && store.currentDeviceID == expectedDeviceID && (outcome == .selected || outcome == .alreadySelected)
            appendRecord(file, store: store, phase: label, result: ok ? "success" : "failed", extra: [
                "targetID": expectedDeviceID, "outcome": String(describing: outcome),
            ])
            return ok
        }

        func cleanupToSpeaker(_ speaker: AudioDevice) async {
            _ = await waitUntil(timeout: .seconds(15)) { !store.isSwitching }
            if store.currentDeviceID != speaker.id {
                store.select(speaker)
                _ = await waitUntil(timeout: .seconds(20)) { !store.isSwitching }
            }
            store.setPanelVisible(false)
        }

        store.setPanelVisible(true)
        store.refresh()
        var foundSpeaker: AudioDevice?
        var foundReceiver: AudioDevice?
        let ready = await waitUntil(timeout: .seconds(12)) {
            foundSpeaker = matchingSpeaker(in: store)
            foundReceiver = matchingAirPlayReceiver(in: store, filter: receiverFilter)
            return foundSpeaker != nil && foundReceiver != nil
        }
        guard ready, let speaker = foundSpeaker, let receiver = foundReceiver,
              case let .coreAudio(speakerUID) = speaker.backend,
              case let .privateRoute(receiverID) = receiver.backend else {
            store.setPanelVisible(false)
            appendRecord(file, store: store, phase: "finish", result: "failed-targets-not-discovered")
            return
        }
        appendRecord(file, store: store, phase: "targets-discovered", result: "ok", extra: [
            "speakerID": speaker.id, "receiverID": receiver.id, "receiverName": receiver.name,
            "receiverAvailable": receiver.isAvailable, "currentDeviceID": store.currentDeviceID as Any? ?? NSNull(),
        ])

        // Hop 1: ensure AirPlay is active & captured.
        if store.currentDeviceID != receiver.id {
            guard receiver.isAvailable else {
                store.setPanelVisible(false)
                appendRecord(file, store: store, phase: "finish", result: "precondition-select-airplay-once-in-control-center")
                return
            }
            guard await switchToDevice(receiver, label: "hop1-airplay") else {
                await cleanupToSpeaker(speaker)
                appendRecord(file, store: store, phase: "finish", result: "failed-hop1-airplay")
                return
            }
        } else {
            appendRecord(file, store: store, phase: "hop1-airplay", result: "already-selected")
        }

        // Pause while playing on AirPlay and confirm currentDeviceID remains valid.
        store.setPanelVisible(false)
        do { try await Task.sleep(for: .seconds(8)) } catch {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "cancelled")
            return
        }
        guard store.currentDeviceID == receiver.id, !store.wantsDiscoveryActive else {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "failed-airplay-selection-lost-while-paused")
            return
        }
        appendRecord(file, store: store, phase: "paused-while-on-airplay", result: "ok")

        // Hop 2: switch to built-in speaker via shortcut while panel is CLOSED, then wait 8s
        // so audiomxd downgrades Detailed -> None and AirPlayXPCHelper dissociates the old leaf.
        guard await switchToTarget(.hal(uid: speakerUID), expectedDeviceID: speaker.id, label: "hop2-speaker-shortcut") else {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "failed-hop2-speaker")
            return
        }
        do { try await Task.sleep(for: .seconds(8)) } catch {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "cancelled")
            return
        }
        appendRecord(file, store: store, phase: "post-leave-dissociation-window", result: "elapsed")

        // Hop 3 (CRITICAL): switch BACK to AirPlay via shortcut while panel is CLOSED (on-demand wake + fresh leaf).
        guard await switchToTarget(.receiver(identifier: receiverID), expectedDeviceID: receiver.id,
                                   label: "hop3-airplay-after-dissociation-shortcut") else {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "failed-hop3-airplay-after-dissociation")
            return
        }
        let autoPaused = await waitUntil(timeout: .seconds(2)) { !store.wantsDiscoveryActive }
        guard autoPaused else {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "failed-discovery-did-not-auto-pause")
            return
        }

        // Hop 4: leave to speaker, wait 8s (dissociate again), open panel, click AirPlay via normal UI path.
        store.setPanelVisible(true)
        guard await switchToDevice(speaker, label: "hop4a-speaker-panel") else {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "failed-hop4a-speaker")
            return
        }
        store.setPanelVisible(false)
        do { try await Task.sleep(for: .seconds(8)) } catch {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "cancelled")
            return
        }
        store.setPanelVisible(true)
        store.refresh()
        var refreshedReceiver: AudioDevice?
        let availableAgain = await waitUntil(timeout: .seconds(10)) {
            if let live = store.devices.first(where: { $0.id == receiver.id }), live.isAvailable {
                refreshedReceiver = live
                return true
            }
            return false
        }
        guard availableAgain, let liveReceiver = refreshedReceiver,
              await switchToDevice(liveReceiver, label: "hop4b-airplay-after-dissociation-panel") else {
            await cleanupToSpeaker(speaker)
            appendRecord(file, store: store, phase: "finish", result: "failed-hop4b-airplay-panel")
            return
        }

        // Clean leave back to built-in speakers before terminating so owned stream is cleanly removed.
        await cleanupToSpeaker(speaker)
        appendRecord(file, store: store, phase: "finish", result: "passed")
    }
}
#endif
