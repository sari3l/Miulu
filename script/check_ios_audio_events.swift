import AVFAudio
import Foundation

/// A simulator executable linked against the real iOS AVFAudio framework. It
/// posts synthetic notifications into an isolated center; no audio is activated.
@main @MainActor
struct IOSAudioEventsChecks {
    static func main() {
        let center = NotificationCenter()
        let session = AVAudioSession.sharedInstance()
        var received: [String] = []
        var assertions = 0

        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            assertions += 1
        }

        func record(_ value: String) {
            check(Thread.isMainThread, "Audio event callbacks must run on the main thread")
            received.append(value)
        }

        var events: IOSPlaybackAudioEvents? = IOSPlaybackAudioEvents(
            notificationCenter: center,
            audioSession: session,
            onInterruptionBegan: { record("began") },
            onInterruptionEnded: { record("ended:\($0)") },
            onOutputDisconnected: { record("disconnected") },
            onMediaServicesReset: { record("reset") }
        )
        weak var weakEvents = events

        func interruption(_ type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions? = nil) {
            var userInfo: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
            if let options { userInfo[AVAudioSessionInterruptionOptionKey] = options.rawValue }
            center.post(name: AVAudioSession.interruptionNotification, object: session, userInfo: userInfo)
        }

        interruption(.began)
        check(received == ["began"], "Interruption begin is delivered exactly once")
        interruption(.ended, options: [.shouldResume])
        check(received.last == "ended:true", "shouldResume is parsed")
        interruption(.ended, options: [])
        check(received.last == "ended:false", "Explicit empty options must not resume")
        interruption(.ended)
        check(received == ["began", "ended:true", "ended:false", "ended:false"],
              "Missing interruption options must still report end without resuming")

        let beforeMalformed = received
        center.post(name: AVAudioSession.interruptionNotification, object: session)
        center.post(name: AVAudioSession.interruptionNotification, object: session,
                    userInfo: [AVAudioSessionInterruptionTypeKey: "not a number"])
        center.post(name: AVAudioSession.interruptionNotification, object: session,
                    userInfo: [AVAudioSessionInterruptionTypeKey: UInt.max])
        center.post(name: AVAudioSession.interruptionNotification, object: NSObject(),
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        check(received == beforeMalformed, "Malformed interruptions and unrelated session objects are ignored")

        let otherRoutes: [AVAudioSession.RouteChangeReason] = [
            .unknown, .newDeviceAvailable, .categoryChange, .override,
            .wakeFromSleep, .noSuitableRouteForCategory, .routeConfigurationChange
        ]
        for reason in otherRoutes {
            center.post(name: AVAudioSession.routeChangeNotification, object: session,
                        userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue])
        }
        center.post(name: AVAudioSession.routeChangeNotification, object: session)
        center.post(name: AVAudioSession.routeChangeNotification, object: session,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: "invalid"])
        check(received == beforeMalformed, "Only output removal causes disconnection, not other route changes")
        center.post(name: AVAudioSession.routeChangeNotification, object: session,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        check(received.last == "disconnected", "Output removal is reported")

        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: session)
        check(received.last == "reset", "Media services reset is reported")
        check(received.count == 6, "Registered events each arrive exactly once and in posting order")

        events = nil
        check(weakEvents == nil, "Observer closures do not retain the helper")
        let beforeReleasePosts = received
        interruption(.began)
        interruption(.ended, options: [.shouldResume])
        center.post(name: AVAudioSession.routeChangeNotification, object: session,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: session)
        check(received == beforeReleasePosts, "Released helper removes all observers and cannot receive callbacks")

        print("PASS: \(assertions) iOS audio event assertions, running on \(ProcessInfo.processInfo.operatingSystemVersionString)")
    }
}
