import Foundation

/// Facts from one initialized product's service database. Callers supply
/// the count of Instant Switches associated with this toggle, not all peers.
struct PrimarySnapshot: Equatable, Sendable {
    enum Transport: Sendable { case wifi, iot, ble, unknown }
    enum Block: Error, Equatable {
        case unsupported, unreachable, invalidTransport, firmware, updating
        case incomplete, full, instantLimit, changed, ambiguous, absent
    }
    let switchID: String
    var name: String
    var transport: Transport
    var toggleIID: Int64
    var supportsMaster: Bool
    var updating: Bool
    var consistent: Bool
    var totalSecondaries: Int
    var instantCount: Int
    var instantLimit: Int

    init(switchID: String, name: String, transport: Transport, toggleIID: Int64,
                supportsMaster: Bool, updating: Bool, consistent: Bool,
                totalSecondaries: Int, instantCount: Int, instantLimit: Int) {
        self.switchID = switchID
        self.name = name
        self.transport = transport
        self.toggleIID = toggleIID
        self.supportsMaster = supportsMaster
        self.updating = updating
        self.consistent = consistent
        self.totalSecondaries = totalSecondaries
        self.instantCount = instantCount
        self.instantLimit = instantLimit
    }

    /// Checks eligibility for a new association only. Changing primaries is a separate operation.
    func block(state: GoIPDispatch) -> Block? {
        guard instantLimit > 0 else { return .unsupported }
        guard state.decision(for: .initiateMasterPairing) == .eligible else { return .unreachable }
        guard transport == .wifi || transport == .iot else { return .invalidTransport }
        guard supportsMaster else { return .firmware }
        guard !updating else { return .updating }
        guard consistent, !switchID.isEmpty, toggleIID > 0, instantCount >= 0,
              totalSecondaries >= instantCount else { return .incomplete }
        guard totalSecondaries < 2 else { return .full }
        guard instantCount < instantLimit else { return .instantLimit }
        return nil
    }
}

/// A row is tied to the verified connection that produced it. Names and
/// service instance numbers may both be identical across accessories.
struct PrimaryChoice: Identifiable {
    let id: UUID
    let name: String
    fileprivate let snapshot: PrimarySnapshot
    fileprivate let session: Verified24

    static func available(_ sessions: [Verified24]) -> [Self] {
        let rows = sessions.compactMap { session -> Self? in
            guard let info = session.currentPrimary, info.block(state: session.state) == nil else { return nil }
            return Self(id: session.connectionID, name: info.name, snapshot: info, session: session)
        }
        let grouped = Dictionary(grouping: rows) { Data($0.snapshot.switchID.utf8) }
        return rows.filter { grouped[Data($0.snapshot.switchID.utf8)]?.count == 1 }
    }

    static func start(selected id: UUID, in rows: [Self], serviceData: Data)
        throws -> GoIPTrial<Verified24> {
        let matches = rows.filter { $0.id == id }
        guard let row = matches.first else { throw PrimarySnapshot.Block.absent }
        guard matches.count == 1 else { throw PrimarySnapshot.Block.ambiguous }
        guard row.session.currentPrimary == row.snapshot else { throw PrimarySnapshot.Block.changed }
        if let reason = row.snapshot.block(state: row.session.state) { throw reason }
        let trial = GoIPTrial(session: row.session)
        try trial.start(serviceData: serviceData, iid: row.snapshot.toggleIID)
        return trial
    }
}
