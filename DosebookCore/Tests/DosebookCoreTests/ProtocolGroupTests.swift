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
