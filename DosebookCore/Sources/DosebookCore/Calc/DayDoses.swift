import Foundation

/// One line of the day's checklist: a dose that is owed, coming later, or already answered.
public struct DayDose: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case overdue, due, later, taken, skipped }
    public var protocolId: String
    /// The scheduled slot it stands for; for a dose outside the schedule, when it was logged.
    public var at: Millis
    public var state: State
    /// The log that answered it, when taken or skipped.
    public var log: DoseLog?
    /// The same before and after logging, so the line stays where it is.
    public var id: String { "\(protocolId):\(Int64(at))" }
}

/// Today's doses across the active protocols, in time order. A logged dose keeps the place
/// of the slot it answered. `slots` says which slot a log was made from, when that is known.
public func dayDoses(_ protocols: [DoseProtocol], _ logs: [DoseLog], _ nowMs: Millis,
                     slots: [String: Millis] = [:]) -> [DayDose] {
    let start = startOfLocalDay(nowMs), end = endOfLocalDay(nowMs)
    var out: [DayDose] = []
    var claimed = Set<String>()
    let active = protocols.filter(\.active)
    // A log that names its protocol is that protocol's; one that names none goes to the first of its compound.
    let ids = Set(active.map(\.id))
    for p in active {
        let answering = logsForProtocol(p, logs)
        let today = logs.filter { l in
            l.at >= start && l.at <= end && !claimed.contains(l.id)
                && (l.protocolId == p.id || (l.peptideId == p.peptideId && !ids.contains(l.protocolId ?? "")))
        }.sorted { $0.at < $1.at }

        // Each log answers one of today's times: the one it was made from, else the nearest it
        // can answer, which is one already passed or one it was taken a little ahead of.
        let times = protocolDoseTimesBetween(p, start, end)
        var free = times
        for l in today {
            claimed.insert(l.id)
            let at: Millis
            if let known = slots[l.id] {
                at = known
            } else {
                at = free.filter { $0 <= l.at || unloggedDoseTimes(p, [l], $0, $0).isEmpty }
                    .min { abs($0 - l.at) < abs($1 - l.at) } ?? l.at
            }
            free.removeAll { $0 == at }
            out.append(DayDose(protocolId: p.id, at: at, state: l.isSkipped ? .skipped : .taken, log: l))
        }

        guard !isPaused(p, nowMs) else { continue }
        // A time earlier today that was missed stays listed, even once a later one is due.
        var pending: [Millis: DayDose.State] = [:]
        for at in free where !unloggedDoseTimes(p, answering, at, at).isEmpty {
            pending[at] = at <= nowMs ? .overdue : .later
        }
        // The one the rest of the app calls due, which may be left over from an earlier day.
        let due = dueStatus(p, nowMs, DueOptions(lastLoggedAt: answering.map(\.at).max()))
        if due.state == .overdue || due.state == .dueNow, let at = due.at, at < start || free.contains(at) {
            pending[at] = due.state == .overdue ? .overdue : .due
        }
        out += pending.sorted { $0.key < $1.key }.map { DayDose(protocolId: p.id, at: $0.key, state: $0.value) }
    }
    // Stable for equal times: protocols keep the order given.
    return out.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
}
