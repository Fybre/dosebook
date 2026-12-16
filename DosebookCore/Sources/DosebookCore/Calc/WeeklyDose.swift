import Foundation

/// Days in an "on" week that carry a dose: the schedule's days, not its times of day, and
/// not thinned by weeks off. A protocol's dose is for one such day, so the week's total is
/// the dose times this. 0 for as-needed, which has no fixed days.
public func doseDaysPerWeek(_ schedule: Schedule) -> Double {
    switch schedule.kind {
    case .daily: return 7
    case .intervalDays: return 7 / max(1, schedule.intervalDays ?? 1)
    case .daysOfWeek: return Double(Set(schedule.daysOfWeek ?? []).count)
    default: return 0
    }
}

/// What one "on" week adds up to at a moment: the day's dose times the dose days.
public func weeklyDoseMcg(_ p: DoseProtocol, _ atMs: Millis) -> Double {
    scheduledDailyMcg(p, atMs) * doseDaysPerWeek(phaseSpanAt(p, atMs)?.schedule ?? p.schedule)
}

/// The dose for one dose day that makes a week come to `weeklyMcg`.
public func dailyDoseMcg(forWeekly weeklyMcg: Double, _ schedule: Schedule) -> Double {
    let days = doseDaysPerWeek(schedule)
    return days > 0 ? weeklyMcg / days : weeklyMcg
}

extension DoseProtocol {
    /// A weekly total the protocol was set up from, if so. The day's dose is worked out from
    /// it, so it stays put when the days change. In `extra`, so backups and sync carry it
    /// and older builds ignore it.
    public var weeklyTargetMcg: Double? {
        get { if case .number(let n)? = extra["iosWeeklyMcg"], n > 0 { n } else { nil } }
        set { if let newValue, newValue > 0 { extra["iosWeeklyMcg"] = .number(newValue) } else { extra.removeValue(forKey: "iosWeeklyMcg") } }
    }
}
