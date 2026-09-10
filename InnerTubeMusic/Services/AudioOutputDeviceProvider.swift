import Foundation
#if os(iOS)
import AVFAudio
#elseif os(macOS)
import CoreAudio
#endif

@MainActor
protocol AudioOutputDeviceProviding: AnyObject {
    var currentOutput: AudioOutputDevice? { get }
    var onOutputChanged: (@MainActor (AudioOutputDevice?) -> Void)? { get set }
    func start()
}

/// Reports the route selected by the OS. Names are presentation only; saved profiles
/// use audio-session port UIDs on iOS and the CoreAudio device UID on macOS.
@MainActor
final class AudioOutputDeviceProvider: AudioOutputDeviceProviding {
    private(set) var currentOutput: AudioOutputDevice?
    var onOutputChanged: (@MainActor (AudioOutputDevice?) -> Void)?
    private var started = false

    #if os(iOS)
    private var routeObserver: NSObjectProtocol?
    #elseif os(macOS)
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var observedDeviceID = AudioObjectID(kAudioObjectUnknown)
    #endif

    init() {
        currentOutput = Self.readCurrentOutput()
    }

    func start() {
        guard !started else { return }
        started = true
        #if os(iOS)
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        #elseif os(macOS)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        systemListener = listener
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, .main, listener
            )
        }
        #endif
        refresh()
    }

    deinit {
        #if os(iOS)
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        #elseif os(macOS)
        if let systemListener {
            for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
                var address = Self.address(selector)
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject), &address, .main, systemListener
                )
            }
        }
        if let deviceListener, observedDeviceID != kAudioObjectUnknown {
            var address = Self.address(kAudioObjectPropertyName)
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &address, .main, deviceListener)
        }
        #endif
    }

    private func refresh() {
        #if os(macOS)
        observeDeviceName(Self.defaultOutputDeviceID())
        #endif
        let output = Self.readCurrentOutput()
        guard output != currentOutput else { return }
        currentOutput = output
        onOutputChanged?(output)
    }

    private static func readCurrentOutput() -> AudioOutputDevice? {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard !outputs.isEmpty else { return nil }
        // Encode tuples instead of concatenating labels, so route order and punctuation
        // cannot accidentally change or collide with an output's identity.
        let identities = outputs.map { [$0.portType.rawValue, $0.uid] }
            .sorted { $0.lexicographicallyPrecedes($1) }
        guard let identityData = try? JSONEncoder().encode(identities),
              let identity = String(data: identityData, encoding: .utf8) else { return nil }
        let names = outputs.map(\.portName).reduce(into: [String]()) { names, name in
            if !names.contains(name) { names.append(name) }
        }
        return AudioOutputDevice(id: "ios:\(identity)", name: names.joined(separator: " + "))
        #elseif os(macOS)
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown,
              let uid = stringProperty(kAudioDevicePropertyDeviceUID, on: deviceID),
              !uid.isEmpty else { return nil }
        let name = stringProperty(kAudioObjectPropertyName, on: deviceID) ?? "Audio Output"
        return AudioOutputDevice(id: "macos:\(uid)", name: name)
        #else
        return nil
        #endif
    }

    #if os(macOS)
    private nonisolated static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func defaultOutputDeviceID() -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var property = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &deviceID
        ) == noErr else { return AudioObjectID(kAudioObjectUnknown) }
        return deviceID
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, on device: AudioObjectID) -> String? {
        var property = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private func observeDeviceName(_ deviceID: AudioObjectID) {
        guard deviceID != observedDeviceID else { return }
        if let deviceListener, observedDeviceID != kAudioObjectUnknown {
            var property = Self.address(kAudioObjectPropertyName)
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &property, .main, deviceListener)
        }
        deviceListener = nil
        observedDeviceID = deviceID
        guard deviceID != kAudioObjectUnknown else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        deviceListener = listener
        var property = Self.address(kAudioObjectPropertyName)
        AudioObjectAddPropertyListenerBlock(deviceID, &property, .main, listener)
    }
    #endif
}
