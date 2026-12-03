import Foundation

/// A named set of protocols taken together, such as the tablets of every morning. It is
/// only how they are shown and logged: every member keeps its own doses, stock and history.
public struct ProtocolGroup: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var protocolIds: [String]

    public init(id: String, name: String, protocolIds: [String]) {
        self.id = id; self.name = name; self.protocolIds = protocolIds
    }
}

extension Settings {
    /// iOS only, in `extra`, so it travels with backups and sync and older builds ignore it.
    public var protocolGroups: [ProtocolGroup] {
        get {
            guard case .array(let items)? = extra["iosProtocolGroups"] else { return [] }
            return items.compactMap { item -> ProtocolGroup? in
                guard case .object(let o) = item, case .string(let id)? = o["id"], case .string(let name)? = o["name"] else { return nil }
                var ids: [String] = []
                if case .array(let a)? = o["protocols"] { ids = a.compactMap { if case .string(let s) = $0 { s } else { nil } } }
                return ProtocolGroup(id: id, name: name, protocolIds: ids)
            }
        }
        set {
            if newValue.isEmpty { extra.removeValue(forKey: "iosProtocolGroups"); return }
            extra["iosProtocolGroups"] = .array(newValue.map { g in
                .object(["id": .string(g.id), "name": .string(g.name), "protocols": .array(g.protocolIds.map { .string($0) })])
            })
        }
    }
}

/// Only doses with no injection site can be logged together: a site has to be chosen each time.
public func canJoinGroup(_ p: DoseProtocol) -> Bool { !routeHasSite(p.route) }

extension AppData {
    /// The group a protocol is in, if any.
    public func group(of protocolId: String) -> ProtocolGroup? {
        settings.protocolGroups.first { $0.protocolIds.contains(protocolId) }
    }

    /// Groups as shown: members that no longer exist are dropped, and a group left empty is not a group.
    public var liveProtocolGroups: [ProtocolGroup] {
        let live = Set(protocols.map(\.id))
        return settings.protocolGroups.compactMap { g in
            let ids = g.protocolIds.filter(live.contains)
            return ids.isEmpty ? nil : ProtocolGroup(id: g.id, name: g.name, protocolIds: ids)
        }
    }

    /// Puts a protocol in a group (leaving any it was in), or starts a new one named `newName`.
    public mutating func addToGroup(_ protocolId: String, groupId: String? = nil, newName: String? = nil) {
        var groups = liveProtocolGroups
        for i in groups.indices { groups[i].protocolIds.removeAll { $0 == protocolId } }
        if let groupId, let i = groups.firstIndex(where: { $0.id == groupId }) {
            groups[i].protocolIds.append(protocolId)
        } else if let name = newName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            groups.append(ProtocolGroup(id: uid(), name: name, protocolIds: [protocolId]))
        }
        settings.protocolGroups = groups.filter { !$0.protocolIds.isEmpty }
    }

    public mutating func removeFromGroup(_ protocolId: String) {
        var groups = liveProtocolGroups
        for i in groups.indices { groups[i].protocolIds.removeAll { $0 == protocolId } }
        settings.protocolGroups = groups.filter { !$0.protocolIds.isEmpty }
    }

    public mutating func renameGroup(_ groupId: String, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var groups = liveProtocolGroups
        if let i = groups.firstIndex(where: { $0.id == groupId }) { groups[i].name = clean }
        settings.protocolGroups = groups
    }
}

extension DoseProtocol {
    /// The stock item this protocol is set to draw from, if one was chosen. In `extra`, so
    /// backups and sync carry it and older builds ignore it.
    public var stockVialId: String? {
        get { extra["iosVialId"]?.stringValue }
        set { if let newValue, !newValue.isEmpty { extra["iosVialId"] = .string(newValue) } else { extra.removeValue(forKey: "iosVialId") } }
    }
}

extension AppData {
    /// The stock item a protocol was told to use, when it can still supply a dose:
    /// same compound, not finished or discarded. Otherwise nil, and the usual pick applies.
    public func chosenVial(for p: DoseProtocol, _ nowMs: Millis) -> Vial? {
        guard let id = p.stockVialId, let v = mine.vials.first(where: { $0.id == id }), v.peptideId == p.peptideId,
              drawableVials([v], p.peptideId, nowMs, v.containerKind).count == 1 else { return nil }
        return v
    }
}
