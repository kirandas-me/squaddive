import AppKit
import SwiftUI

/// The person's connections to services: which accounts are connected, and connecting new ones. A connection is only saved
/// once it works, so a sign-in someone walks away from leaves nothing behind.
@MainActor
final class Connections: ObservableObject {
    static let shared = Connections()

    /// One account of a service. Google's covers several servers, everything else has one.
    struct Account: Identifiable, Hashable {
        var id: String { servers[0].name }
        var servers: [Extensions.ServerConfig]
        var names: Set<String> { Set(servers.map(\.name)) }
        var label: String? { servers[0].account }
        var on: Bool { !servers[0].disabled }
        /// Set up by a plugin, so it's changed there.
        var plugin: String? { servers[0].source.hasPrefix("plugin:") ? String(servers[0].source.dropFirst(7)) : nil }
    }

    /// A service with its accounts; servers from outside the directory stand on their own.
    struct Service: Identifiable, Hashable {
        var id: String
        var connector: Connector?
        var accounts: [Account]
        var name: String { connector?.name ?? accounts.first?.servers[0].name ?? id }
    }

    enum Step: Equatable { case starting, browser(URL), checking, failed(String) }

    /// What is happening right now, by service id.
    @Published private(set) var steps: [String: Step] = [:]
    /// What to carry on with once a service is connected (work in a chat that needed it).
    var then: [String: () -> Void] = [:]
    private var tasks: [String: Task<String?, Never>] = [:]
    private var byServer: [String: String] = [:]

    // MARK: What's connected

    func services(_ servers: [Extensions.ServerConfig]) -> [Service] {
        var order: [String] = [], groups: [String: (Connector?, [Extensions.ServerConfig])] = [:]
        for s in servers {
            let c = Connector.of(s), key = c?.id ?? s.name
            if groups[key] == nil { order.append(key); groups[key] = (c, []) }
            groups[key]!.1.append(s)
        }
        return order.map { key in
            let (c, list) = groups[key]!
            let accounts = c?.id == "google"
                ? Dictionary(grouping: list) { GoogleAccount.slot(of: $0.name) }.sorted { $0.key < $1.key }.map { Account(servers: $0.value) }
                : list.map { Account(servers: [$0]) }
            return Service(id: key, connector: c, accounts: accounts)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func service(_ id: String) -> Service? { services(Extensions.shared.servers).first { $0.id == id } }

    // MARK: Connecting

    /// Connects a service, or another account of it. `again` signs in once more to an account that's already there.
    /// Returns nil when it worked, else what went wrong.
    @discardableResult
    func connect(_ c: Connector, key: String? = nil, own: MCPAuth.Client? = nil, again: Account? = nil) async -> String? {
        await run(c.id) { try await self.connecting(c, key: key, own: own, again: again) }
    }

    /// Adds a server by address or command. When the address wants a sign-in, the browser opens for it.
    @discardableResult
    func add(_ config: Extensions.ServerConfig, key: String? = nil) async -> String? {
        await run(config.name) { try await self.adding(config, key: key) }
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
        withAnimation(Motion.soft) { steps[id] = nil }
    }

    func clear(_ id: String) { if case .failed = steps[id] { withAnimation(Motion.soft) { steps[id] = nil } } }

    private func run(_ id: String, _ work: @escaping @MainActor () async throws -> Void) async -> String? {
        if let old = tasks[id] { old.cancel(); _ = await old.value }
        withAnimation(Motion.soft) { steps[id] = .starting }
        let task = Task { @MainActor () -> String? in
            do { try await work(); return nil } catch {
                if Task.isCancelled || (error as? MCPAuth.AuthError)?.m == "Cancelled." { return "Cancelled." }
                return error.localizedDescription
            }
        }
        tasks[id] = task
        let failure = await task.value
        // A newer attempt may have taken over while this one was ending.
        guard tasks[id] == task else { return failure }
        tasks[id] = nil
        if failure == nil { then.removeValue(forKey: id)?() }
        withAnimation(Motion.soft) { steps[id] = failure == nil || failure == "Cancelled." ? nil : .failed(failure!) }
        return failure
    }

    /// The browser is open for this server.
    func waiting(_ server: String, at url: URL) {
        guard let id = byServer[server] else { return }
        withAnimation(Motion.soft) { steps[id] = .browser(url) }
    }

    /// Shows a step without connecting anything (screenshots).
    func preview(_ step: Step?, for id: String) { withAnimation(Motion.soft) { steps[id] = step } }

    private func checking(_ id: String) { withAnimation(Motion.soft) { steps[id] = .checking } }

    private func connecting(_ c: Connector, key: String?, own: MCPAuth.Client?, again: Account?) async throws {
        if c.auth == .google {
            let slot = again.map { GoogleAccount.slot(of: $0.id) } ?? GoogleAccount.shared.freeSlot
            let first = GoogleAccount.name(GoogleAccount.services[0], slot)
            byServer[first] = c.id
            defer { byServer[first] = nil }
            try await GoogleAccount.shared.signIn(slot: slot)
            return
        }
        let name = again?.id ?? Extensions.shared.freeName(c.id)
        var config = again?.servers[0] ?? c.config(named: name)
        config.disabled = false
        if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            let before = MCPAuth.token(for: name)
            MCPAuth.store(.key(key, for: c.url ?? ""), for: name)
            do { try await settle(config, id: c.id, new: again == nil) } catch {
                if let before { MCPAuth.store(before, for: name); MCPHub.shared.reconnect(name) } else { MCPAuth.signOut(name) }
                throw error
            }
            return
        }
        switch c.auth {
        case .open where again == nil: try await settle(config, id: c.id, new: true)
        case .key(let what, _): throw MCPAuth.AuthError("Paste your \(what.lowercased()) first.")
        case .ownApp where own == nil && MCPAuth.client(for: c.url ?? "") == nil: throw MCPAuth.AuthError("Add the app's client ID first.")
        default: try await signIn(config, id: c.id, own: own, new: again == nil)
        }
    }

    private func adding(_ config: Extensions.ServerConfig, key: String?) async throws {
        var c = config
        c.name = Extensions.shared.freeName(config.name)
        if let key, !key.isEmpty { MCPAuth.store(.key(key, for: c.url ?? ""), for: c.name) }
        let probe = MCPClient(config: c)
        await probe.start()
        let works = probe.status == "ready"
        probe.stop()
        if Task.isCancelled { MCPAuth.signOut(c.name); throw MCPAuth.AuthError("Cancelled.", cancelled: true) }
        if works { Extensions.shared.upsertServer(c); return }
        if probe.needsAuth, key?.isEmpty != false, c.isRemote { try await signIn(c, id: config.name, own: nil, new: true); return }
        MCPAuth.signOut(c.name)
        throw MCPAuth.AuthError(probe.needsAuth ? "The service didn't accept that key." : probe.lastError ?? "It didn't answer.")
    }

    /// Signs in from the browser, then saves the connection with the account's name.
    private func signIn(_ config: Extensions.ServerConfig, id: String, own: MCPAuth.Client?, new: Bool) async throws {
        byServer[config.name] = id
        defer { byServer[config.name] = nil }
        let others = Extensions.shared.servers.filter { $0.name != config.name && $0.connector == config.connector && config.connector != nil }
        let label = try await MCPAuth.signIn(server: config.name, url: config.url ?? "", own: own, another: !others.isEmpty)
        var c = config
        // A name the person gave the account stays. The same person can have two workspaces, so equal names get a number.
        if let label, c.account == nil {
            let same = others.filter { $0.account == label || $0.account?.hasPrefix("\(label) (") == true }.count
            c.account = same == 0 ? label : "\(label) (\(same + 1))"
        }
        do { try await settle(c, id: id, new: new) } catch { if new { MCPAuth.signOut(c.name) }; throw error }
    }

    /// Saves the connection and waits for it to answer; a new one that doesn't is taken out again.
    private func settle(_ config: Extensions.ServerConfig, id: String, new: Bool) async throws {
        checking(id)
        Extensions.shared.upsertServer(config)
        MCPHub.shared.reconnect(config.name)
        // A command may have to download its package first.
        let limit = config.isRemote ? 45.0 : 120.0, start = Date()
        while Date().timeIntervalSince(start) < limit {
            if Task.isCancelled { if new { Extensions.shared.removeServer(config.name) }; throw MCPAuth.AuthError("Cancelled.", cancelled: true) }
            guard let c = MCPHub.shared.clients[config.name] else { break }
            if c.status == "ready" { return }
            if c.status != "starting" {
                let why = c.needsAuth ? "\(Connector.of(config)?.name ?? config.name) didn't accept it. Check that it's complete and still valid." : c.lastError ?? "It didn't answer."
                if new { Extensions.shared.removeServer(config.name) }
                throw MCPAuth.AuthError(why)
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if new { Extensions.shared.removeServer(config.name) }
        throw MCPAuth.AuthError("It took too long to answer. Try again.")
    }

    // MARK: Managing accounts

    func set(_ a: Account, on: Bool) { withAnimation(Motion.snap) { Extensions.shared.update(a.names) { $0.disabled = !on } } }
    func rename(_ a: Account, to label: String) {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        Extensions.shared.update(a.names) { $0.account = l.isEmpty ? nil : l }
    }

    func disconnect(_ a: Account) {
        if GoogleAccount.handles(a.servers[0].url ?? "") { Task { await GoogleAccount.shared.signOut(slot: GoogleAccount.slot(of: a.id)) }; return }
        withAnimation(Motion.soft) { Extensions.shared.removeServers(a.names) }
    }

    /// Sets what agents may do with some of a service's tools, for all its accounts. `rule` nil follows the trust setting.
    func rule(_ tools: [String], _ rule: String?, in service: Service) {
        Extensions.shared.update(Set(service.accounts.flatMap(\.servers).map(\.name))) { s in tools.forEach { s.rules[$0] = rule } }
    }
}
