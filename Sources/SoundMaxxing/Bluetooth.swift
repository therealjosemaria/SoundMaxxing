import CoreBluetooth
import Foundation
import IOBluetooth

/// A paired Bluetooth audio device that isn't connected right now.
struct PairedSpeaker {
    let address: String  // e.g. "aa-bb-cc-11-22-33"
    let name: String

    /// CoreAudio names Bluetooth outputs after their address, e.g. "AA-BB-CC-11-22-33:output".
    var outputUID: String { address.uppercased().replacingOccurrences(of: ":", with: "-") + ":output" }
}

enum Bluetooth {
    /// Whether macOS lets SoundMaxxing use Bluetooth. Until its question is answered, reading the paired
    /// devices waits for the answer, so the panel reads them only once it's allowed.
    static var allowed: Bool { CBManager.authorization == .allowedAlways }

    static func disconnectedSpeakers() -> [PairedSpeaker] {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return paired.compactMap { device in
            guard device.deviceClassMajor == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorAudio),
                  !device.isConnected(), let address = device.addressString else { return nil }
            return PairedSpeaker(address: address, name: device.name ?? address)
        }
    }

    /// Connects the speaker and waits for macOS to add it as a sound output.
    /// Returns the output's UID, or nil if it didn't show up. Blocks; call it off the main thread.
    static func connect(_ speaker: PairedSpeaker, timeout: TimeInterval = 15) -> String? {
        guard let device = IOBluetoothDevice(addressString: speaker.address) else { return nil }
        if !device.isConnected() {
            guard device.openConnection() == kIOReturnSuccess else { return nil }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let output = Audio.outputDevices().first(where: { $0.uid == speaker.outputUID || $0.name == speaker.name }) {
                return output.uid
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }
}
