import CoreAudio
import Darwin
import Foundation

/// Whether any other app is playing sound, from macOS's list of sound processes (macOS 14 and later). It
/// needs no sound running in SoundMaxxing, so Multi-Speaker can rest while nothing plays and start again
/// the moment something does.
///
/// macOS doesn't say when a process starts or stops playing, so while Multi-Speaker plays, `anyPlaying`
/// is asked along with the timing check every 2 seconds. While it rests, `watch` waits for what macOS
/// does say: an output device starting to run somewhere, or a sound process appearing. Nothing is
/// checked on a timer then.
final class OtherApps {
    private let queue: DispatchQueue
    private var listeners: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)] = []

    init(queue: DispatchQueue) { self.queue = queue }

    /// Whether another app is playing now. Reads every sound process: ask it only every so often.
    static func anyPlaying() -> Bool {
        var addr = Audio.address(kAudioHardwarePropertyProcessObjectList)
        guard AudioObjectHasProperty(Audio.system, &addr) else { return true }  // before macOS 14: never rest
        let own = getpid()
        return Audio.ids(Audio.system, kAudioHardwarePropertyProcessObjectList).contains { process in
            guard Audio.value(process, kAudioProcessPropertyIsRunningOutput, or: UInt32(0)) != 0,
                  Audio.value(process, kAudioProcessPropertyPID, or: pid_t(0)) != own else { return false }
            // macOS's voice processing runs whenever the Mac's own speakers do.
            return !(Audio.string(process, kAudioProcessPropertyBundleID) ?? "").hasPrefix("com.apple.CoreSpeech")
        }
    }

    /// Calls `onPlay` on the queue once another app plays, then stops watching.
    func watch(_ onPlay: @escaping () -> Void) {
        stop()
        let check: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, !self.listeners.isEmpty, Self.anyPlaying() else { return }
            self.stop()
            onPlay()
        }
        listen(Audio.system, kAudioHardwarePropertyProcessObjectList, check)
        for device in Audio.outputDevices() { listen(device.id, kAudioDevicePropertyDeviceIsRunningSomewhere, check) }
        let output = Audio.defaultOutput
        if !Audio.outputDevices().contains(where: { $0.id == output }) { listen(output, kAudioDevicePropertyDeviceIsRunningSomewhere, check) }
        if Self.anyPlaying() {
            stop()
            onPlay()
        }
    }

    func stop() {
        for (object, selector, block) in listeners {
            var addr = Audio.address(selector)
            AudioObjectRemovePropertyListenerBlock(object, &addr, queue, block)
        }
        listeners = []
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ block: @escaping AudioObjectPropertyListenerBlock) {
        var addr = Audio.address(selector)
        if AudioObjectAddPropertyListenerBlock(object, &addr, queue, block) == noErr { listeners.append((object, selector, block)) }
    }
}
