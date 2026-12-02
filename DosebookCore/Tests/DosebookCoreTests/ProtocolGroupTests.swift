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
