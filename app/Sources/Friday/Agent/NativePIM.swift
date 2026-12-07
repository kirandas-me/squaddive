import Contacts
import EventKit
import Foundation

/// Native Calendar, Reminders and Contacts through EventKit / Contacts.framework — fast, structured, and it works
/// without granting Friday "Automation" control of the Calendar app (the AppleScript path macOS kept blocking).
/// iCloud, Google, Exchange and any other account added in System Settings › Internet Accounts all show up here.
@MainActor
enum NativePIM {
    static let store = EKEventStore()
    static let contactStore = CNContactStore()

    static var calendarAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    static var remindersAuthorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }
    static var contactsAuthorized: Bool { CNContactStore.authorizationStatus(for: .contacts) == .authorized }

    struct Denied: Error, LocalizedError {
        let what: String
        var errorDescription: String? { "\(what) access denied — Friday isn't allowed to read \(what.lowercased()) (System Settings › Privacy & Security › \(what))." }
    }

    static func ensureEvents() async throws {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return
        case .notDetermined, .writeOnly:
            if try await store.requestFullAccessToEvents() { return }
            throw Denied(what: "Calendars")
        default: throw Denied(what: "Calendars")
        }
    }

    static func ensureReminders() async throws {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return
        case .notDetermined, .writeOnly:
            if try await store.requestFullAccessToReminders() { return }
            throw Denied(what: "Reminders")
        default: throw Denied(what: "Reminders")
        }
    }

    static func ensureContacts() async throws {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return
        case .notDetermined:
            if try await contactStore.requestAccess(for: .contacts) { return }
            throw Denied(what: "Contacts")
        default: throw Denied(what: "Contacts")
        }
    }

    // MARK: Dates

    static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()

    /// Accepts ISO 8601 (with or without zone/time), "today", "tomorrow", "+3d", "+2h", or anything Alarms understands.
    static func date(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if let d = iso.date(from: s) { return d }
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current; f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        let cal = Calendar.current
        switch s.lowercased() {
        case "now": return Date()
        case "today": return cal.startOfDay(for: Date())
        case "tomorrow": return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date()))
        default: break
        }
        if let m = s.range(of: #"^\+(\d+)([mhdw])$"#, options: .regularExpression) {
            let body = s[m].dropFirst()
            let n = Int(body.dropLast()) ?? 0
            let unit: Calendar.Component = ["m": .minute, "h": .hour, "d": .day, "w": .weekOfYear][String(body.last!)]!
            return cal.date(byAdding: unit, value: n, to: Date())
        }
        return Alarms.parseWhen(s)
    }

    static func fmt(_ d: Date?, allDay: Bool = false) -> String {
        guard let d else { return "" }
        if allDay { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d) }
        let f = ISO8601DateFormatter(); f.timeZone = .current; f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    // MARK: Calendar

    static func calendarTool(_ input: [String: Any]) async -> Tools.Outcome {
        let action = input["action"] as? String ?? "list_events"
        do {
            if action.contains("reminder") || action == "list_lists" { return try await reminders(action, input) }
            try await ensureEvents()
            switch action {
            case "list_calendars":
                let cals = store.calendars(for: .event).map { "- \($0.title) (\($0.source.title))\($0.allowsContentModifications ? "" : " · read-only")" }
                return Tools.Outcome(content: cals.joined(separator: "\n"), summary: "\(cals.count) calendars")
            case "list_events", "search":
                let start = date(input["from"] as? String) ?? Calendar.current.startOfDay(for: Date())
                let end = date(input["to"] as? String) ?? start.addingTimeInterval(7 * 86400)
                var cals = store.calendars(for: .event)
                if let c = input["calendar"] as? String, !c.isEmpty { cals = cals.filter { $0.title.localizedCaseInsensitiveContains(c) } }
                let pred = store.predicateForEvents(withStart: start, end: end, calendars: cals.isEmpty ? nil : cals)
                var events = store.events(matching: pred).sorted { $0.startDate < $1.startDate }
                if let q = input["query"] as? String, !q.isEmpty {
                    events = events.filter { ($0.title ?? "").localizedCaseInsensitiveContains(q) || ($0.location ?? "").localizedCaseInsensitiveContains(q) || ($0.notes ?? "").localizedCaseInsensitiveContains(q) }
                }
                let rows: [[String: Any]] = events.prefix(200).map { e in
                    var r: [String: Any] = ["id": e.eventIdentifier ?? "", "title": e.title ?? "", "start": fmt(e.startDate, allDay: e.isAllDay),
                                            "end": fmt(e.endDate, allDay: e.isAllDay), "calendar": e.calendar.title]
                    if e.isAllDay { r["all_day"] = true }
                    if let l = e.location, !l.isEmpty { r["location"] = l }
                    if let u = e.url { r["url"] = u.absoluteString }
                    if let n = e.notes, !n.isEmpty { r["notes"] = String(n.prefix(400)) }
                    if let a = e.attendees, !a.isEmpty { r["attendees"] = a.compactMap { $0.name ?? $0.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") } }
                    return r
                }
                let data = try JSONSerialization.data(withJSONObject: ["from": fmt(start), "to": fmt(end), "events": rows], options: [.prettyPrinted])
                return Tools.Outcome(content: String(decoding: data, as: UTF8.self), summary: "Calendar · \(rows.count) events")
            case "create_event":
                guard let title = input["title"] as? String, let start = date(input["start"] as? String) else {
                    return Tools.Outcome(content: "create_event needs `title` and `start`.", isError: true, summary: "Missing fields")
                }
                let e = EKEvent(eventStore: store)
                e.title = title
                e.isAllDay = input["all_day"] as? Bool ?? false
                e.startDate = start
                e.endDate = date(input["end"] as? String) ?? start.addingTimeInterval(e.isAllDay ? 86400 : 3600)
                e.location = input["location"] as? String
                e.notes = input["notes"] as? String
                if let u = input["url"] as? String { e.url = URL(string: u) }
                e.calendar = pickCalendar(input["calendar"] as? String, for: .event) ?? store.defaultCalendarForNewEvents
                if let m = input["alert_minutes"] as? Int { e.addAlarm(EKAlarm(relativeOffset: TimeInterval(-60 * m))) }
                try store.save(e, span: .thisEvent, commit: true)
                return Tools.Outcome(content: "Created “\(title)” on \(e.calendar.title) at \(fmt(e.startDate, allDay: e.isAllDay)). id: \(e.eventIdentifier ?? "")", summary: "Event · \(title)")
            case "update_event", "delete_event":
                guard let id = input["id"] as? String, let e = store.event(withIdentifier: id) else {
                    return Tools.Outcome(content: "No event with that id — list events first.", isError: true, summary: "Event not found")
                }
                if action == "delete_event" {
                    try store.remove(e, span: .thisEvent, commit: true)
                    return Tools.Outcome(content: "Deleted “\(e.title ?? "")”.", summary: "Deleted event")
                }
                if let t = input["title"] as? String { e.title = t }
                if let s = date(input["start"] as? String) { let len = e.endDate.timeIntervalSince(e.startDate); e.startDate = s; e.endDate = s.addingTimeInterval(len) }
                if let en = date(input["end"] as? String) { e.endDate = en }
                if let l = input["location"] as? String { e.location = l }
                if let n = input["notes"] as? String { e.notes = n }
                try store.save(e, span: .thisEvent, commit: true)
                return Tools.Outcome(content: "Updated “\(e.title ?? "")” → \(fmt(e.startDate)).", summary: "Updated event")
            default:
                return Tools.Outcome(content: "Unknown action \(action).", isError: true, summary: "Unknown action")
            }
        } catch {
            return Tools.Outcome(content: error.localizedDescription, isError: true, summary: "Calendar · \(error.localizedDescription.prefix(50))")
        }
    }

    private static func pickCalendar(_ name: String?, for type: EKEntityType) -> EKCalendar? {
        guard let name, !name.isEmpty else { return nil }
        return store.calendars(for: type).first { $0.title.caseInsensitiveCompare(name) == .orderedSame && $0.allowsContentModifications }
            ?? store.calendars(for: type).first { $0.title.localizedCaseInsensitiveContains(name) && $0.allowsContentModifications }
    }

    private static func reminders(_ action: String, _ input: [String: Any]) async throws -> Tools.Outcome {
        try await ensureReminders()
        switch action {
        case "list_lists":
            let l = store.calendars(for: .reminder).map { "- \($0.title)" }
            return Tools.Outcome(content: l.joined(separator: "\n"), summary: "\(l.count) lists")
        case "list_reminders":
            var cals = store.calendars(for: .reminder)
            if let c = input["list"] as? String, !c.isEmpty { cals = cals.filter { $0.title.localizedCaseInsensitiveContains(c) } }
            let done = input["include_completed"] as? Bool ?? false
            let pred = done ? store.predicateForReminders(in: cals) : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: cals)
            let items: [EKReminder] = await withCheckedContinuation { c in store.fetchReminders(matching: pred) { c.resume(returning: $0 ?? []) } }
            let rows: [[String: Any]] = items.prefix(300).map { r in
                var o: [String: Any] = ["id": r.calendarItemIdentifier, "title": r.title ?? "", "list": r.calendar.title, "done": r.isCompleted]
                if let d = r.dueDateComponents?.date ?? r.dueDateComponents.flatMap({ Calendar.current.date(from: $0) }) { o["due"] = fmt(d) }
                if let n = r.notes, !n.isEmpty { o["notes"] = String(n.prefix(300)) }
                if r.priority > 0 { o["priority"] = r.priority }
                return o
            }
            let data = try JSONSerialization.data(withJSONObject: ["reminders": rows], options: [.prettyPrinted])
            return Tools.Outcome(content: String(decoding: data, as: UTF8.self), summary: "Reminders · \(rows.count)")
        case "add_reminder":
            guard let title = input["title"] as? String else { return Tools.Outcome(content: "add_reminder needs `title`.", isError: true, summary: "Missing title") }
            let r = EKReminder(eventStore: store)
            r.title = title
            r.notes = input["notes"] as? String
            r.calendar = pickCalendar(input["list"] as? String, for: .reminder) ?? store.defaultCalendarForNewReminders()
            if let d = date(input["due"] as? String) {
                r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
                r.addAlarm(EKAlarm(absoluteDate: d))
            }
            if let p = input["priority"] as? Int { r.priority = p }
            try store.save(r, commit: true)
            return Tools.Outcome(content: "Added “\(title)” to \(r.calendar.title). id: \(r.calendarItemIdentifier)", summary: "Reminder · \(title)")
        case "complete_reminder":
            guard let id = input["id"] as? String, let r = store.calendarItem(withIdentifier: id) as? EKReminder else {
                return Tools.Outcome(content: "No reminder with that id — list reminders first.", isError: true, summary: "Not found")
            }
            r.isCompleted = true
            try store.save(r, commit: true)
            return Tools.Outcome(content: "Completed “\(r.title ?? "")”.", summary: "Completed reminder")
        default:
            return Tools.Outcome(content: "Unknown action \(action).", isError: true, summary: "Unknown action")
        }
    }

    // MARK: Contacts

    static func contactsTool(_ input: [String: Any]) async -> Tools.Outcome {
        do {
            try await ensureContacts()
            let q = (input["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                                           CNContactJobTitleKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactBirthdayKey,
                                           CNContactPostalAddressesKey, CNContactNoteKey, CNContactIdentifierKey, CNContactRelationsKey] as [CNKeyDescriptor]
            let store = contactStore
            let found: [CNContact] = try await Task.detached {
                if q.isEmpty { return [] }
                var out = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: q), keysToFetch: keys)
                if out.isEmpty, q.contains("@") { out = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingEmailAddress: q), keysToFetch: keys) }
                if out.isEmpty, q.filter(\.isNumber).count >= 6 { out = try store.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: q)), keysToFetch: keys) }
                return out
            }.value
            guard !q.isEmpty else { return Tools.Outcome(content: "Give a `query` (name, email or phone).", isError: true, summary: "No query") }
            let rows: [[String: Any]] = found.prefix(25).map { c in
                var o: [String: Any] = ["name": [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")]
                if !c.nickname.isEmpty { o["nickname"] = c.nickname }
                if !c.organizationName.isEmpty { o["company"] = c.organizationName }
                if !c.jobTitle.isEmpty { o["title"] = c.jobTitle }
                if !c.phoneNumbers.isEmpty { o["phones"] = c.phoneNumbers.map { $0.value.stringValue } }
                if !c.emailAddresses.isEmpty { o["emails"] = c.emailAddresses.map { $0.value as String } }
                if let b = c.birthday { o["birthday"] = [b.year.map(String.init), b.month.map { String(format: "%02d", $0) }, b.day.map { String(format: "%02d", $0) }].compactMap { $0 }.joined(separator: "-") }
                if let a = c.postalAddresses.first { o["address"] = CNPostalAddressFormatter.string(from: a.value, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", ") }
                if !c.contactRelations.isEmpty { o["relations"] = c.contactRelations.map { "\(CNLabeledValue<NSString>.localizedString(forLabel: $0.label ?? "")): \($0.value.name)" } }
                return o
            }
            let data = try JSONSerialization.data(withJSONObject: ["contacts": rows], options: [.prettyPrinted])
            return Tools.Outcome(content: rows.isEmpty ? "No contacts match “\(q)”." : String(decoding: data, as: UTF8.self), summary: "Contacts · \(rows.count) for \(q)")
        } catch {
            return Tools.Outcome(content: error.localizedDescription, isError: true, summary: "Contacts · \(error.localizedDescription.prefix(50))")
        }
    }
}

extension Tools {
    static var pimDefinitions: [[String: Any]] {
        [
            tool("calendar",
                 "The user's calendars and reminders, natively (every account in System Settings › Internet Accounts: iCloud, Google, Exchange…). Prefer this over AppleScript. Actions: list_events {from, to, calendar?, query?} (defaults: today → +7 days), create_event {title, start, end?, all_day?, location?, notes?, url?, calendar?, alert_minutes?}, update_event {id, …}, delete_event {id}, list_calendars, list_reminders {list?, include_completed?}, add_reminder {title, due?, notes?, list?, priority?}, complete_reminder {id}, list_lists. Dates: ISO 8601 (local time if no zone), today, tomorrow, +3d, +2h.",
                 ["action": ["type": "string", "enum": ["list_events", "search", "create_event", "update_event", "delete_event", "list_calendars",
                                                         "list_reminders", "add_reminder", "complete_reminder", "list_lists"]],
                  "from": ["type": "string"], "to": ["type": "string"], "query": ["type": "string"], "calendar": ["type": "string"],
                  "id": ["type": "string"], "title": ["type": "string"], "start": ["type": "string"], "end": ["type": "string"],
                  "all_day": ["type": "boolean"], "location": ["type": "string"], "notes": ["type": "string"], "url": ["type": "string"],
                  "alert_minutes": ["type": "integer"], "list": ["type": "string"], "include_completed": ["type": "boolean"],
                  "due": ["type": "string"], "priority": ["type": "integer"]],
                 required: ["action"]),
            tool("contacts",
                 "Look people up in the user's Contacts (all accounts): phone numbers, emails, birthday, company, address, relations. {query: name, email or phone}.",
                 ["query": ["type": "string"]], required: ["query"]),
        ]
    }
}
