import Foundation

/// A service agents can work in: what it is, where its official MCP server lives, and how someone connects it.
struct Connector: Identifiable, Hashable {
    enum Auth: Hashable {
        /// Signs in from the browser. The app registers itself, so there's nothing to set up.
        case browser
        /// Works straight away.
        case open
        /// Needs a key from the service: what it's called there, and where to get one.
        case key(name: String, page: String)
        /// Signs in from the browser with an app the person creates once in the service: where, and how.
        case ownApp(page: String, steps: [String])
        /// Google's own flow: one sign-in for mail, calendar, tasks and contacts.
        case google
    }

    enum Category: String, CaseIterable {
        case work = "Work", design = "Design", developer = "Developer", business = "Business", research = "Research", everyday = "Everyday"
    }

    let id: String
    let name: String
    let line: String
    let category: Category
    var url: String? = nil
    /// A server that runs on this Mac instead of the service's own.
    var command: [String] = []
    var auth: Auth = .browser
    var site: String
    /// The environment variable a local server reads its key from.
    var keyVariable: String? = nil
    /// Something to do before connecting.
    var before: String? = nil

    var host: String { URL(string: site)?.host?.replacingOccurrences(of: "www.", with: "") ?? site }

    func config(named name: String) -> Extensions.ServerConfig {
        var c = Extensions.ServerConfig(name: name)
        c.url = url
        if let first = command.first { c.command = first; c.args = Array(command.dropFirst()) }
        c.connector = id
        return c
    }

    /// Connects with nothing to fill in first.
    var oneClick: Bool {
        switch auth { case .browser, .open, .google: return true; case .key, .ownApp: return false }
    }

    /// The service someone means by its name ("Google Calendar" is part of Google).
    static func named(_ s: String) -> Connector? {
        let n = s.lowercased().trimmingCharacters(in: .whitespaces)
        if let c = all.first(where: { $0.id == n || $0.name.lowercased() == n }) { return c }
        if GoogleAccount.isGoogleName(n.replacingOccurrences(of: " ", with: "-")) { return find("google") }
        return ["jira": "atlassian", "confluence": "atlassian", "hugging face": "huggingface"][n].flatMap(find)
    }

    static func find(_ id: String) -> Connector? { all.first { $0.id == id } }

    /// Which service a server belongs to: the one it was added for, else the one at the same address or with the same command.
    static func of(_ s: Extensions.ServerConfig) -> Connector? {
        if let id = s.connector, let c = find(id) { return c }
        if let u = s.url { return GoogleAccount.handles(u) ? find("google") : all.first { $0.url.map { same($0, u) } ?? false } }
        guard let cmd = s.command else { return nil }
        return all.first { !$0.command.isEmpty && $0.command == [cmd] + s.args }
    }

    /// For a server that isn't in the directory, so its page and its sign-in work the same way.
    static func standIn(for s: Extensions.ServerConfig) -> Connector {
        Connector(id: s.name, name: s.name, line: "", category: .work, url: s.url, site: s.url.flatMap { URL(string: $0)?.host }.map { "https://" + $0 } ?? "")
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        func bare(_ s: String) -> String { var s = s.lowercased(); while s.hasSuffix("/") { s.removeLast() }; return s }
        return bare(a) == bare(b)
    }

    static func matching(_ query: String) -> [Connector] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        let byName = all.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.id.contains(q.lowercased()) }
        return byName + all.filter { c in !byName.contains(c) && (c.line.localizedCaseInsensitiveContains(q) || c.category.rawValue.localizedCaseInsensitiveContains(q)) }
    }

    /// The ones shown first.
    static let featured = ["google", "notion", "slack", "linear", "github", "figma", "atlassian", "canva", "hubspot", "stripe", "granola", "airtable"]

    /// Every address here was checked against the service's own server; how each signs in comes from what that server announces.
    static let all: [Connector] = [
        .init(id: "google", name: "Google", line: "Read and send mail, and manage your calendar, tasks and contacts", category: .work, auth: .google, site: "https://workspace.google.com"),
        .init(id: "notion", name: "Notion", line: "Search, write and organise pages and databases", category: .work, url: "https://mcp.notion.com/mcp", site: "https://www.notion.com"),
        .init(id: "slack", name: "Slack", line: "Search conversations, read channels and send messages", category: .work, url: "https://mcp.slack.com/mcp",
              auth: .ownApp(page: "https://api.slack.com/apps?new_app=1", steps: [
                "Create an app in your workspace, and turn on Model Context Protocol for it.",
                "On OAuth & Permissions, add the redirect URL below and the user scopes you want to allow.",
                "Copy the Client ID and Client Secret from Basic Information."]), site: "https://slack.com"),
        .init(id: "linear", name: "Linear", line: "Create, find and update issues, projects and cycles", category: .work, url: "https://mcp.linear.app/mcp", site: "https://linear.app"),
        .init(id: "atlassian", name: "Jira & Confluence", line: "Work with Jira issues and Confluence pages", category: .work, url: "https://mcp.atlassian.com/v1/mcp", site: "https://www.atlassian.com"),
        .init(id: "asana", name: "Asana", line: "Plan projects and keep tasks moving", category: .work, url: "https://mcp.asana.com/v2/mcp",
              auth: .ownApp(page: "https://app.asana.com/0/my-apps", steps: [
                "Create a new app and choose MCP app as its type.",
                "Add the redirect URL below. It has to match exactly.",
                "Copy the Client ID and Client secret."]), site: "https://asana.com"),
        .init(id: "monday", name: "monday.com", line: "Read and update boards, items and docs", category: .work, url: "https://mcp.monday.com/mcp", site: "https://monday.com"),
        .init(id: "clickup", name: "ClickUp", line: "Manage tasks, lists, docs and time", category: .work, url: "https://mcp.clickup.com/mcp", site: "https://clickup.com"),
        .init(id: "todoist", name: "Todoist", line: "Add, find and complete tasks", category: .work, url: "https://ai.todoist.net/mcp", site: "https://www.todoist.com"),
        .init(id: "airtable", name: "Airtable", line: "Read and edit bases, tables and records", category: .work, url: "https://mcp.airtable.com/mcp", site: "https://airtable.com"),
        .init(id: "coda", name: "Coda", line: "Search and edit docs and their tables", category: .work, url: "https://coda.io/apis/mcp", site: "https://coda.io"),
        .init(id: "granola", name: "Granola", line: "Look things up in your meeting notes", category: .work, url: "https://mcp.granola.ai/mcp", site: "https://www.granola.ai"),
        .init(id: "fireflies", name: "Fireflies", line: "Search meeting transcripts and summaries", category: .work, url: "https://api.fireflies.ai/mcp", site: "https://fireflies.ai"),
        .init(id: "calendly", name: "Calendly", line: "Manage event types, bookings and availability", category: .work, url: "https://mcp.calendly.com", site: "https://calendly.com"),
        .init(id: "cal-com", name: "Cal.com", line: "Book meetings and manage your schedule", category: .work, url: "https://mcp.cal.com/mcp", site: "https://cal.com"),
        .init(id: "box", name: "Box", line: "Find, read and organise files", category: .work, url: "https://mcp.box.com",
              auth: .ownApp(page: "https://app.box.com/master/integrations", steps: [
                "In the Admin Console, open Integrations and add an unlisted Box MCP server.",
                "Add the redirect URL below and choose what it may do.",
                "Copy the generated Client ID and Client Secret."]), site: "https://www.box.com"),
        .init(id: "dropbox", name: "Dropbox", line: "Find, read and share files", category: .work, url: "https://mcp.dropbox.com/mcp", site: "https://www.dropbox.com"),
        .init(id: "zapier", name: "Zapier", line: "Run actions in thousands of other apps", category: .work, url: "https://mcp.zapier.com/api/v1/connect", site: "https://zapier.com"),
        .init(id: "make", name: "Make", line: "Run your automation scenarios", category: .work, url: "https://mcp.make.com", site: "https://www.make.com"),
        .init(id: "typeform", name: "Typeform", line: "Build forms and read their responses", category: .work, url: "https://api.typeform.com/mcp", site: "https://www.typeform.com"),
        .init(id: "tally", name: "Tally", line: "Build forms and read their responses", category: .work, url: "https://api.tally.so/mcp", site: "https://tally.so"),
        .init(id: "jotform", name: "Jotform", line: "Build forms and read submissions", category: .work, url: "https://mcp.jotform.com", site: "https://www.jotform.com"),

        .init(id: "figma", name: "Figma", line: "Read designs and turn them into code", category: .design, url: "http://127.0.0.1:3845/mcp", auth: .open, site: "https://www.figma.com",
              before: "This works through the Figma app on your Mac. Open a file there, switch to Dev Mode, and turn on the desktop MCP server in the right sidebar."),
        .init(id: "canva", name: "Canva", line: "Create, find and export designs", category: .design, url: "https://mcp.canva.com/mcp", site: "https://www.canva.com"),
        .init(id: "miro", name: "Miro", line: "Read boards and add to them", category: .design, url: "https://mcp.miro.com", site: "https://miro.com"),
        .init(id: "gamma", name: "Gamma", line: "Make presentations, documents and pages", category: .design, url: "https://mcp.gamma.app/mcp", site: "https://gamma.app"),
        .init(id: "webflow", name: "Webflow", line: "Edit sites, pages and CMS content", category: .design, url: "https://mcp.webflow.com/mcp", site: "https://webflow.com"),
        .init(id: "wix", name: "Wix", line: "Build and manage Wix sites", category: .design, url: "https://mcp.wix.com/mcp", site: "https://www.wix.com"),
        .init(id: "wordpress", name: "WordPress.com", line: "Manage posts, pages and site stats", category: .design, url: "https://public-api.wordpress.com/wpcom/v2/mcp/v1", site: "https://wordpress.com"),
        .init(id: "cloudinary", name: "Cloudinary", line: "Upload, find and transform images and video", category: .design, url: "https://asset-management.mcp.cloudinary.com/mcp", site: "https://cloudinary.com"),
        .init(id: "excalidraw", name: "Excalidraw", line: "Sketch diagrams in a hand-drawn style", category: .design, url: "https://mcp.excalidraw.com/mcp", auth: .open, site: "https://excalidraw.com"),
        .init(id: "lovable", name: "Lovable", line: "Build and change web apps", category: .design, url: "https://mcp.lovable.dev", site: "https://lovable.dev"),

        .init(id: "github", name: "GitHub", line: "Work with repositories, issues and pull requests", category: .developer, url: "https://api.githubcopilot.com/mcp/",
              auth: .key(name: "Personal access token", page: "https://github.com/settings/personal-access-tokens/new"), site: "https://github.com"),
        .init(id: "gitlab", name: "GitLab", line: "Work with projects, issues and merge requests", category: .developer, url: "https://gitlab.com/api/v4/mcp", site: "https://gitlab.com"),
        .init(id: "sentry", name: "Sentry", line: "Investigate errors and performance issues", category: .developer, url: "https://mcp.sentry.dev/mcp", site: "https://sentry.io"),
        .init(id: "vercel", name: "Vercel", line: "Check deployments, logs and projects", category: .developer, url: "https://mcp.vercel.com", site: "https://vercel.com"),
        .init(id: "supabase", name: "Supabase", line: "Query and manage databases and projects", category: .developer, url: "https://mcp.supabase.com/mcp", site: "https://supabase.com"),
        .init(id: "neon", name: "Neon", line: "Query and branch Postgres databases", category: .developer, url: "https://mcp.neon.tech/mcp", site: "https://neon.com"),
        .init(id: "planetscale", name: "PlanetScale", line: "Query databases and review schema changes", category: .developer, url: "https://mcp.pscale.dev/mcp/planetscale", site: "https://planetscale.com"),
        .init(id: "prisma", name: "Prisma", line: "Create and manage Prisma Postgres databases", category: .developer, url: "https://mcp.prisma.io/mcp", site: "https://www.prisma.io"),
        .init(id: "cloudflare", name: "Cloudflare", line: "Manage Workers, DNS, storage and more", category: .developer, url: "https://mcp.cloudflare.com/mcp", site: "https://www.cloudflare.com"),
        .init(id: "netlify", name: "Netlify", line: "Deploy and manage sites", category: .developer, url: "https://netlify-mcp.netlify.app/mcp", site: "https://www.netlify.com"),
        .init(id: "railway", name: "Railway", line: "Deploy services and read their logs", category: .developer, url: "https://mcp.railway.com", site: "https://railway.com"),
        .init(id: "grafana", name: "Grafana", line: "Query dashboards, metrics and alerts", category: .developer, url: "https://mcp.grafana.com/mcp", site: "https://grafana.com"),
        .init(id: "buildkite", name: "Buildkite", line: "Inspect pipelines, builds and logs", category: .developer, url: "https://mcp.buildkite.com/mcp", site: "https://buildkite.com"),
        .init(id: "postman", name: "Postman", line: "Work with collections, environments and APIs", category: .developer, url: "https://mcp.postman.com/mcp", site: "https://www.postman.com"),
        .init(id: "sanity", name: "Sanity", line: "Query and edit structured content", category: .developer, url: "https://mcp.sanity.io", site: "https://www.sanity.io"),
        .init(id: "resend", name: "Resend", line: "Send and track email from your domain", category: .developer, url: "https://mcp.resend.com/mcp", site: "https://resend.com"),
        .init(id: "context7", name: "Context7", line: "Look up current docs for any library", category: .developer, url: "https://mcp.context7.com/mcp", auth: .open, site: "https://context7.com"),
        .init(id: "deepwiki", name: "DeepWiki", line: "Ask questions about any public repository", category: .developer, url: "https://mcp.deepwiki.com/mcp", auth: .open, site: "https://deepwiki.com"),
        .init(id: "microsoft-learn", name: "Microsoft Learn", line: "Search Microsoft's official documentation", category: .developer, url: "https://learn.microsoft.com/api/mcp", auth: .open, site: "https://learn.microsoft.com"),
        .init(id: "aws-knowledge", name: "AWS Knowledge", line: "Search AWS documentation and guidance", category: .developer, url: "https://knowledge-mcp.global.api.aws", auth: .open, site: "https://aws.amazon.com"),
        .init(id: "playwright", name: "Playwright", line: "Test web pages in a real browser", category: .developer, command: ["npx", "-y", "@playwright/mcp@latest"], auth: .open, site: "https://playwright.dev"),

        .init(id: "hubspot", name: "HubSpot", line: "Work with contacts, companies, deals and tickets", category: .business, url: "https://mcp.hubspot.com",
              auth: .ownApp(page: "https://app.hubspot.com/l/developer", steps: [
                "In HubSpot, open Development, then MCP Connectors, and create one.",
                "Add the redirect URL below.",
                "Copy the Client ID and Client secret from its details page."]), site: "https://www.hubspot.com"),
        .init(id: "stripe", name: "Stripe", line: "Look up customers, payments and subscriptions", category: .business, url: "https://mcp.stripe.com", site: "https://stripe.com"),
        .init(id: "paypal", name: "PayPal", line: "Create invoices and look up transactions", category: .business, url: "https://mcp.paypal.com/mcp", site: "https://www.paypal.com"),
        .init(id: "square", name: "Square", line: "Manage orders, items and customers", category: .business, url: "https://mcp.squareup.com/mcp", site: "https://squareup.com"),
        .init(id: "intercom", name: "Intercom", line: "Search conversations and customers", category: .business, url: "https://mcp.intercom.com/mcp", site: "https://www.intercom.com"),
        .init(id: "attio", name: "Attio", line: "Search and update your CRM", category: .business, url: "https://mcp.attio.com/mcp", site: "https://attio.com"),
        .init(id: "apollo", name: "Apollo", line: "Find people and companies to reach", category: .business, url: "https://mcp.apollo.io/mcp", site: "https://www.apollo.io"),
        .init(id: "klaviyo", name: "Klaviyo", line: "Review campaigns, flows and audiences", category: .business, url: "https://mcp.klaviyo.com/mcp", site: "https://www.klaviyo.com"),
        .init(id: "ahrefs", name: "Ahrefs", line: "Research keywords, backlinks and rankings", category: .business, url: "https://api.ahrefs.com/mcp/mcp", site: "https://ahrefs.com"),
        .init(id: "semrush", name: "Semrush", line: "Research search traffic and competitors", category: .business, url: "https://mcp.semrush.com/v1/mcp", site: "https://www.semrush.com"),
        .init(id: "posthog", name: "PostHog", line: "Query product analytics and feature flags", category: .business, url: "https://mcp.posthog.com/mcp", site: "https://posthog.com"),
        .init(id: "amplitude", name: "Amplitude", line: "Ask questions of your product data", category: .business, url: "https://mcp.amplitude.com/mcp", site: "https://amplitude.com"),
        .init(id: "mixpanel", name: "Mixpanel", line: "Ask questions of your product data", category: .business, url: "https://mcp.mixpanel.com/mcp", site: "https://mixpanel.com"),
        .init(id: "mercury", name: "Mercury", line: "Look up balances, transactions and cards", category: .business, url: "https://mcp.mercury.com/mcp", site: "https://mercury.com"),
        .init(id: "ramp", name: "Ramp", line: "Review spend, cards and reimbursements", category: .business, url: "https://ramp-mcp-remote.ramp.com/mcp", site: "https://ramp.com"),

        .init(id: "exa", name: "Exa", line: "Search the web and read pages", category: .research, url: "https://mcp.exa.ai/mcp", auth: .open, site: "https://exa.ai"),
        .init(id: "tavily", name: "Tavily", line: "Search, extract and crawl the web", category: .research, url: "https://mcp.tavily.com/mcp", site: "https://www.tavily.com"),
        .init(id: "firecrawl", name: "Firecrawl", line: "Turn web pages into clean text", category: .research, url: "https://mcp.firecrawl.dev/v2/mcp", auth: .open, site: "https://www.firecrawl.dev"),
        .init(id: "brave-search", name: "Brave Search", line: "Search the web privately", category: .research, command: ["npx", "-y", "@brave/brave-search-mcp-server"],
              auth: .key(name: "API key", page: "https://api-dashboard.search.brave.com/app/keys"), site: "https://brave.com", keyVariable: "BRAVE_API_KEY"),
        .init(id: "huggingface", name: "Hugging Face", line: "Find models, datasets and papers", category: .research, url: "https://huggingface.co/mcp", auth: .open, site: "https://huggingface.co"),
        .init(id: "readwise", name: "Readwise", line: "Search your highlights and saved reading", category: .research, url: "https://mcp2.readwise.io/mcp", site: "https://readwise.io"),

        .init(id: "strava", name: "Strava", line: "Look back at your runs, rides and stats", category: .everyday, url: "https://mcp.strava.com/mcp", site: "https://www.strava.com"),
        .init(id: "instacart", name: "Instacart", line: "Turn recipes into shopping lists", category: .everyday, url: "https://mcp.instacart.com/mcp", auth: .open, site: "https://www.instacart.com"),
        .init(id: "kiwi", name: "Kiwi.com", line: "Search flights", category: .everyday, url: "https://mcp.kiwi.com", auth: .open, site: "https://www.kiwi.com"),
    ]
}

/// A skill worth having, from the most installed ones on skills.sh. `installs` is that site's count from December 2026.
struct PopularSkill: Identifiable, Hashable {
    var id: String { repo + "/" + name }
    let name: String
    let title: String
    let line: String
    let symbol: String
    let repo: String
    let path: String
    let installs: Int

    static let all: [PopularSkill] = [
        .init(name: "find-skills", title: "Find skills", line: "Finds and installs the right skill for a job", symbol: "sparkle.magnifyingglass", repo: "vercel-labs/skills", path: "skills/find-skills", installs: 4_926_810),
        .init(name: "agent-browser", title: "Agent browser", line: "Drives websites from the command line", symbol: "macwindow.on.rectangle", repo: "vercel-labs/agent-browser", path: "skills/agent-browser", installs: 2_265_046),
        .init(name: "hyperframes", title: "HyperFrames", line: "Makes and edits videos from HTML", symbol: "film.stack", repo: "heygen-com/hyperframes", path: "skills/hyperframes", installs: 2_033_851),
        .init(name: "grill-me", title: "Grill me", line: "Interviews you until a plan holds up", symbol: "flame", repo: "mattpocock/skills", path: "skills/productivity/grill-me", installs: 1_771_568),
        .init(name: "frontend-design", title: "Frontend design", line: "Gives interfaces a point of view", symbol: "paintbrush.pointed", repo: "anthropics/skills", path: "skills/frontend-design", installs: 1_301_668),
        .init(name: "remotion-best-practices", title: "Remotion", line: "Makes videos in React", symbol: "play.rectangle", repo: "remotion-dev/skills", path: "skills/remotion-best-practices", installs: 1_173_341),
        .init(name: "web-design-guidelines", title: "Web design guidelines", line: "Reviews a site for usability and accessibility", symbol: "checklist", repo: "vercel-labs/agent-skills", path: "skills/web-design-guidelines", installs: 1_024_161),
        .init(name: "vercel-react-best-practices", title: "React best practices", line: "Writes faster React and Next.js", symbol: "atom", repo: "vercel-labs/agent-skills", path: "skills/react-best-practices", installs: 1_020_830),
        .init(name: "to-spec", title: "To spec", line: "Turns a conversation into a written spec", symbol: "doc.append", repo: "mattpocock/skills", path: "skills/engineering/to-spec", installs: 959_646),
        .init(name: "emil-design-eng", title: "Design engineering", line: "Polishes motion and small details", symbol: "wand.and.stars", repo: "emilkowalski/skills", path: "skills/emil-design-eng", installs: 563_878),
        .init(name: "supabase-postgres-best-practices", title: "Postgres best practices", line: "Writes better queries and schemas", symbol: "cylinder.split.1x2", repo: "supabase/agent-skills", path: "skills/supabase-postgres-best-practices", installs: 531_832),
        .init(name: "brainstorming", title: "Brainstorming", line: "Shapes an idea before any work starts", symbol: "lightbulb", repo: "obra/superpowers", path: "skills/brainstorming", installs: 478_292),
        .init(name: "skill-creator", title: "Skill creator", line: "Writes and improves skills", symbol: "hammer", repo: "anthropics/skills", path: "skills/skill-creator", installs: 474_835),
        .init(name: "systematic-debugging", title: "Systematic debugging", line: "Finds the cause before fixing anything", symbol: "ladybug", repo: "obra/superpowers", path: "skills/systematic-debugging", installs: 390_821),
        .init(name: "pptx", title: "PowerPoint", line: "Creates and edits slide decks", symbol: "rectangle.on.rectangle.angled", repo: "anthropics/skills", path: "skills/pptx", installs: 286_050),
        .init(name: "pdf", title: "PDF", line: "Reads, fills, merges and makes PDFs", symbol: "doc.richtext", repo: "anthropics/skills", path: "skills/pdf", installs: 258_540),
        .init(name: "docx", title: "Word", line: "Creates and edits documents", symbol: "doc.text", repo: "anthropics/skills", path: "skills/docx", installs: 245_742),
        .init(name: "webapp-testing", title: "Web app testing", line: "Tests a web app you're building", symbol: "testtube.2", repo: "anthropics/skills", path: "skills/webapp-testing", installs: 243_768),
        .init(name: "xlsx", title: "Excel", line: "Builds and cleans up spreadsheets", symbol: "tablecells", repo: "anthropics/skills", path: "skills/xlsx", installs: 225_144),
        .init(name: "mcp-builder", title: "Connector builder", line: "Builds a connector for a service you use", symbol: "powerplug", repo: "anthropics/skills", path: "skills/mcp-builder", installs: 163_354),
        .init(name: "canvas-design", title: "Canvas design", line: "Designs posters and visual art", symbol: "photo.artframe", repo: "anthropics/skills", path: "skills/canvas-design", installs: 161_279),
        .init(name: "theme-factory", title: "Theme factory", line: "Gives documents and slides one look", symbol: "swatchpalette", repo: "anthropics/skills", path: "skills/theme-factory", installs: 119_191),
        .init(name: "doc-coauthoring", title: "Co-authoring", line: "Writes a document with you, step by step", symbol: "text.badge.plus", repo: "anthropics/skills", path: "skills/doc-coauthoring", installs: 117_774),
        .init(name: "algorithmic-art", title: "Algorithmic art", line: "Makes generative art in code", symbol: "scribble.variable", repo: "anthropics/skills", path: "skills/algorithmic-art", installs: 110_557),
    ]

    static func count(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1000 ? "\(n / 1000)K" : "\(n)"
    }
}
