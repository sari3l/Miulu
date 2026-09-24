#if os(iOS)
import AVFAudio
import Foundation

/// Reports system audio events without deciding whether playback should resume.
/// The owner retains playback intent and its generation alongside the player.
@MainActor
final class IOSPlaybackAudioEvents {
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private let onInterruptionBegan: @MainActor () -> Void
    private let onInterruptionEnded: @MainActor (Bool) -> Void
    private let onOutputDisconnected: @MainActor () -> Void
    private let onMediaServicesReset: @MainActor () -> Void

    init(
        notificationCenter: NotificationCenter = .default,
        audioSession: AVAudioSession = .sharedInstance(),
        onInterruptionBegan: @escaping @MainActor () -> Void,
        onInterruptionEnded: @escaping @MainActor (Bool) -> Void,
        onOutputDisconnected: @escaping @MainActor () -> Void,
        onMediaServicesReset: @escaping @MainActor () -> Void
    ) {
        self.notificationCenter = notificationCenter
        self.onInterruptionBegan = onInterruptionBegan
        self.onInterruptionEnded = onInterruptionEnded
        self.onOutputDisconnected = onOutputDisconnected
        self.onMediaServicesReset = onMediaServicesReset

        observers.append(notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: audioSession, queue: .main
        ) { [weak self] notification in
            guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
            let options = AVAudioSession.InterruptionOptions(rawValue:
                notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            // NotificationCenter's explicit .main queue guarantees this call
            // runs on the main thread, preserving ordering without queued Tasks.
            MainActor.assumeIsolated {
                switch type {
                case .began:
                    self?.onInterruptionBegan()
                case .ended:
                    self?.onInterruptionEnded(options.contains(.shouldResume))
                @unknown default:
                    break
                }
            }
        })

        observers.append(notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: audioSession, queue: .main
        ) { [weak self] notification in
            guard let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: value) == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self?.onOutputDisconnected() }
        })

        observers.append(notificationCenter.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: audioSession, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onMediaServicesReset() }
        })
    }

    isolated deinit {
        for observer in observers { notificationCenter.removeObserver(observer) }
    }
}
#endif
