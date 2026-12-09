import Foundation

// A break's real use, counted from its progress events (one per `step`
// minutes of use iOS attributes to the break's items).
//
// iOS attributes use from the owner's other devices to these items too: a
// Mac's Safari time on youtube.com counts against the YouTube app, even with
// Share Across Devices off on both devices. That use arrives when the other
// device's activity syncs in, as a burst of events within milliseconds. Use
// on this phone accrues in real time, so its events arrive about `step`
// minutes apart. Events closer together than `burstWindow` are synced use
// and are not counted; the first event of a burst is uncounted when the
// second arrives.
struct BreakUsage: Codable, Equatable {
    static let burstWindow: TimeInterval = 5

    private(set) var countedMinutes = 0
    private(set) var ignoredMinutes = 0
    private var lastEventAt: Date?
    private var lastEventCounted = false

    mutating func record(step: Int, at now: Date) {
        if let last = lastEventAt, now.timeIntervalSince(last) < Self.burstWindow {
            if lastEventCounted {
                countedMinutes -= step
                ignoredMinutes += step
                lastEventCounted = false
            }
            ignoredMinutes += step
        } else {
            countedMinutes += step
            lastEventCounted = true
        }
        lastEventAt = now
    }
}
