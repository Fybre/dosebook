import Testing
import Foundation
@testable import DosebookCore

@Suite struct ProtocolGroupTests {
    private func data() -> AppData {
        var d = AppData()
        for id in ["a", "b", "c"] {
            d.protocols.append(makeProtocol(id: id, peptideId: id, name: id, startedAt: 0, route: .oral, schedule: Schedule(kind: .daily)))
        }
        return d
    }

    @Test func newGroupHoldsTheProtocolAndSurvivesStorage() throws {
        var d = data()
        d.addToGroup("a", newName: "  Morning  ")
        d.addToGroup("b", groupId: d.settings.protocolGroups[0].id)
        let again = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        #expect(again.liveProtocolGroups.map(\.name) == ["Morning"])
        #expect(again.liveProtocolGroups[0].protocolIds == ["a", "b"])
        #expect(again.group(of: "b")?.name == "Morning")
        #expect(again.group(of: "c") == nil)
    }

    @Test func aProtocolIsInOneGroupAndEmptyGroupsGoAway() {
        var d = data()
        d.addToGroup("a", newName: "One")
        d.addToGroup("a", newName: "Two")
        #expect(d.liveProtocolGroups.map(\.name) == ["Two"])
        d.removeFromGroup("a")
        #expect(d.liveProtocolGroups.isEmpty)
        #expect(d.settings.extra["iosProtocolGroups"] == nil)
    }

    @Test func deletedProtocolsDropOutOfTheirGroup() {
        var d = data()
        d.addToGroup("a", newName: "G")
        d.addToGroup("b", groupId: d.settings.protocolGroups[0].id)
        d.removeProtocol("a")
        #expect(d.liveProtocolGroups[0].protocolIds == ["b"])
    }

    @Test func blankNamesAreIgnoredAndInjectionsCannotJoin() {
        var d = data()
        d.addToGroup("a", newName: "   ")
        #expect(d.liveProtocolGroups.isEmpty)
        #expect(canJoinGroup(d.protocols[0]))
        #expect(!canJoinGroup(makeProtocol(startedAt: 0, route: .subcutaneous, schedule: Schedule(kind: .daily))))
    }
}

@Suite("Protocol stock choice")
struct ProtocolStockChoiceTests {
    @Test func loggingDrawsFromTheChosenItemNotTheAutomaticOne() {
        var d = AppData()
        d.activeProfileId = "me"
        let soon = vial("soon", peptideId: "x", strengthMg: 10, state: .sealed, expiresAt: local(2030, 1, 1))
        let later = vial("later", peptideId: "x", strengthMg: 10, state: .sealed, expiresAt: local(2031, 1, 1))
        d.vials = [soon, later]
        var p = makeProtocol(startedAt: local(2026, 1, 1), schedule: Schedule(kind: .daily))
        p.stockVialId = "later"
        d.protocols = [p]
        _ = d.addLog(DoseLog(id: "", profileId: "", protocolId: "p1", peptideId: "x", at: local(2026, 6, 1), doseMcg: 100, route: .subcutaneous))
        #expect(d.logs.first?.vialId == "later")
    }

    @Test func aFinishedChoiceFallsBackToAutomatic() {
        var d = AppData()
        d.activeProfileId = "me"
        d.vials = [vial("gone", peptideId: "x", state: .finished), vial("ok", peptideId: "x", state: .sealed)]
        var p = makeProtocol(startedAt: local(2026, 1, 1), schedule: Schedule(kind: .daily))
        p.stockVialId = "gone"
        d.protocols = [p]
        #expect(d.chosenVial(for: p, local(2026, 6, 1)) == nil)
    }
}

@Suite("Delete all stock of a compound")
struct DeleteAllStockTests {
    @Test func removesOnlyThatCompoundAndEmptiedOrders() {
        var d = AppData()
        d.activeProfileId = "me"
        d.vials = [vial("a", peptideId: "x"), vial("b", peptideId: "x", state: .finished), vial("c", peptideId: "y")]
        #expect(d.removeAllVials(of: "x") == 2)
        #expect(d.vials.map(\.id) == ["c"])
    }
}

@Suite("Weekly dose")
struct WeeklyDoseTests {
    @Test func theDaysCountNotTheTimesOrTheCycle() {
        #expect(doseDaysPerWeek(Schedule(kind: .daily, timesOfDay: ["08:00", "20:00"], cycleWeeksOn: 4, cycleWeeksOff: 1)) == 7)
        #expect(doseDaysPerWeek(Schedule(kind: .daysOfWeek, daysOfWeek: [1, 3, 5])) == 3)
        #expect(doseDaysPerWeek(Schedule(kind: .intervalDays, intervalDays: 3.5)) == 2)
        #expect(doseDaysPerWeek(Schedule(kind: .asNeeded)) == 0)
    }

    @Test func changingTheDaysKeepsTheWeekAndMovesTheDay() {
        let three = Schedule(kind: .daysOfWeek, daysOfWeek: [1, 3, 5])
        let five = Schedule(kind: .daysOfWeek, daysOfWeek: [1, 2, 3, 4, 5])
        let day3 = dailyDoseMcg(forWeekly: 1500, three), day5 = dailyDoseMcg(forWeekly: 1500, five)
        #expect(day3 == 500 && day5 == 300)
        var p = makeProtocol(startedAt: local(2026, 1, 1), schedule: five)
        p.doseMcg = day5
        #expect(weeklyDoseMcg(p, local(2026, 6, 1)) == 1500)
    }

    @Test func theWeeklyTargetRoundTripsInExtra() throws {
        var p = makeProtocol(startedAt: 0, schedule: Schedule(kind: .daily))
        p.weeklyTargetMcg = 700
        var d = AppData()
        d.protocols = [p]
        let again = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        #expect(again.protocols.first?.weeklyTargetMcg == 700)
        p.weeklyTargetMcg = nil
        #expect(p.extra["iosWeeklyMcg"] == nil)
    }
}

@Suite("Day checklist")
struct DayDosesTests {
    private func protocols() -> [DoseProtocol] {
        [makeProtocol(startedAt: local(2026, 1, 1), schedule: Schedule(kind: .daily, timesOfDay: ["09:00", "21:00"]))]
    }

    @Test func aLoggedDoseKeepsItsSlotAndItsPlace() {
        let now = local(2026, 6, 1, 10, 0)
        let before = dayDoses(protocols(), [], now)
        #expect(before.map(\.state) == [.due, .later])
        let log = DoseLog(id: "l", profileId: "me", protocolId: "p1", peptideId: "x", at: now, doseMcg: 100, route: .subcutaneous)
        let after = dayDoses(protocols(), [log], now)
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.map(\.state) == [.taken, .later])
    }

    @Test func aKnownSlotWinsOverTheNearestOne() {
        let now = local(2026, 6, 1, 20, 30)
        let log = DoseLog(id: "l", profileId: "me", protocolId: "p1", peptideId: "x", at: now, doseMcg: 100, route: .subcutaneous)
        var bound = log
        bound.slotAt = local(2026, 6, 1, 9, 0)
        let rows = dayDoses(protocols(), [bound], now)
        #expect(rows.first { $0.log != nil }?.at == local(2026, 6, 1, 9, 0))
    }
}

@Suite("Day checklist, missed earlier")
struct DayDosesMissedTests {
    @Test func anEarlierMissedTimeStaysListed() {
        let p = makeProtocol(startedAt: local(2026, 1, 1), schedule: Schedule(kind: .daily, timesOfDay: ["09:00", "21:00"]))
        #expect(dayDoses([p], [], local(2026, 6, 1, 21, 10)).map(\.state) == [.overdue, .due])
    }
}

@Suite("Day checklist, left over")
struct DayDosesLeftOverTests {
    @Test func yesterdaysDoseTakenThisMorningDoesNotTickTonights() {
        let p = makeProtocol(startedAt: local(2026, 1, 1), schedule: Schedule(kind: .daily, timesOfDay: ["23:00"]))
        let log = DoseLog(id: "l", profileId: "me", protocolId: "p1", peptideId: "x", at: local(2026, 6, 1, 8, 0), doseMcg: 100, route: .subcutaneous)
        let rows = dayDoses([p], [log], local(2026, 6, 1, 9, 0))
        #expect(rows.map(\.state) == [.taken, .later])
        #expect(rows.last?.at == local(2026, 6, 1, 23, 0))
    }
}

@Suite("Day checklist, one log one dose")
struct DayDosesOneLogTests {
    @Test func takingTheMorningDoseLateLeavesTheEveningOne() {
        let p = makeProtocol(startedAt: local(2026, 1, 1), schedule: Schedule(kind: .daily, timesOfDay: ["07:00", "19:00"]))
        let now = local(2026, 6, 1, 16, 43)
        var log = DoseLog(id: "l", profileId: "me", protocolId: "p1", peptideId: "x", at: now, doseMcg: 100, route: .subcutaneous)
        log.slotAt = local(2026, 6, 1, 7, 0)
        let rows = dayDoses([p], [log], now)
        // Within a few hours of its time, so the app calls it due.
        #expect(rows.map(\.state) == [.taken, .due])
        // The reminders and the day's count agree: the evening dose is still to come.
        #expect(unloggedDoseTimes(p, [log], now, local(2026, 6, 1, 23, 59)) == [local(2026, 6, 1, 19, 0)])
        let day = dayBreakdown([p], [log], now, nowMs: now)
        if case .taken = day.protocols[0].slots[0].1 {} else { Issue.record("the morning slot should be the taken one") }
    }
}
