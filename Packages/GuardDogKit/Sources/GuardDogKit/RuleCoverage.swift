import Foundation

extension Rule {
    /// Whether the rule is about nothing but connections `row` covers: the same program, and a direction, ports,
    /// protocol and servers within the row's. The rules the Monitor's Reset lets go of, so GuardDog asks about those
    /// connections again; a rule that reaches further (any server, a whole domain for a host) stays. `addresses` are the
    /// row's hosts' addresses, for rules made for those rather than for a name.
    public func isWithin(_ row: Rule, addresses: Set<String> = []) -> Bool {
        guard case let .program(wanted) = row.process, case let .program(program) = process else { return false }
        let sameProgram = program.checksIdentity ? program.identity.key == wanted.identity.key : program.identity.path == wanted.identity.path
        guard sameProgram, row.direction == .both || direction == row.direction, row.ports.isAny || ports == row.ports,
              row.transport == nil || transport == row.transport
        else { return false }
        return remote.isWithin(row.remote, addresses: addresses)
    }
}

extension RemoteMatch {
    /// Whether every server this matches, `other` matches too.
    func isWithin(_ other: RemoteMatch, addresses: Set<String>) -> Bool {
        if case .any = other { return true }
        let entries = entries.map(HostName.normalized)
        switch (other, self) {
        case let (.hosts(wanted), .hosts):
            let wanted = Set(wanted.map(HostName.normalized))
            return !entries.isEmpty && entries.allSatisfy(wanted.contains)
        case let (.domains(wanted), .hosts), let (.domains(wanted), .domains):
            let wanted = wanted.map(HostName.normalized)
            return !entries.isEmpty && entries.allSatisfy { entry in wanted.contains { entry == $0 || entry.hasSuffix("." + $0) } }
        case let (.addresses(wanted), .addresses):
            let wanted = Set(wanted.map(HostName.normalized))
            return !entries.isEmpty && entries.allSatisfy(wanted.contains)
        case (.hosts, .addresses), (.domains, .addresses):
            let known = Set(addresses.map(HostName.normalized))
            return !entries.isEmpty && entries.allSatisfy(known.contains)
        case (.localNetwork, .addresses):
            return !entries.isEmpty && entries.allSatisfy { IPAddress($0)?.scope == .localNetwork }
        case (.localNetwork, .localNetwork), (.multicast, .multicast), (.broadcast, .broadcast), (.bonjour, .bonjour):
            return true
        default:
            return false
        }
    }
}
