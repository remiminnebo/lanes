import AppKit
import Combine
import ServiceManagement
import SwiftUI

@main
struct LanesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            Panel()
                .environmentObject(delegate.router)
                .environmentObject(delegate.router.board)
        } label: {
            MenuBarIcon(router: delegate.router)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let router = Router()
    private var previewWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `open Lanes.app --args --window` shows the panel in a normal window, for screenshots.
        guard CommandLine.arguments.contains("--window") else { return }
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Lanes"
        window.contentView = NSHostingView(rootView: Panel().environmentObject(router).environmentObject(router.board))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        previewWindow = window
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Taps die with the process anyway; stopping them first unmutes apps without a click.
        router.shutdown()
    }
}

private struct MenuBarIcon: View {
    @ObservedObject var router: Router

    var body: some View {
        Image(systemName: "arrow.triangle.branch")
            .accessibilityLabel(router.activeLaneCount > 0 ? "Lanes, \(router.activeLaneCount) routed" : "Lanes")
    }
}

// MARK: - Panel

struct Panel: View {
    @EnvironmentObject private var router: Router
    @StateObject private var ui = PanelUI()

    private let stateTick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if router.permission != .authorized { permissionCard }
            SectionLabel("Everything else")
            systemRow
            Rule()
            SectionLabel("Apps")
            appList
            Rule()
            SectionLabel("Outputs")
            outputs
            Rule()
            footer
        }
        .frame(width: 368)
        .onAppear {
            ui.visible = true
            router.refreshPermission(); router.refreshPlaying(); router.refreshVolumes()
            router.setMetering(true)
        }
        .onDisappear { ui.visible = false; router.setMetering(false) }
        .onReceive(stateTick) { _ in
            guard ui.visible else { return }
            router.refreshPermission(); router.refreshPlaying(); router.refreshVolumes()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lanes").font(.system(size: 15, weight: .semibold))
                Text("Each app to its own speaker.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if router.activeLaneCount > 0 {
                Text("\(router.activeLaneCount) live")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lanes needs to hear your apps")
                .font(.system(size: 12.5, weight: .semibold))
            Text(router.permission == .denied
                 ? "Turn on Lanes under System Audio Recording Only in Privacy & Security."
                 : "macOS asks once. Lanes only passes sound through; it never records or saves it.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(router.permission == .denied ? "Open Privacy & Security" : "Allow") {
                router.requestPermission()
            }
            .controlSize(.small)
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    // MARK: System output

    private var systemRow: some View {
        Row(
            icon: AnyView(SymbolTile(symbol: "speaker.wave.2.fill")),
            title: "System output",
            subtitle: AnyView(Text("Apps without a lane")),
            meterKey: nil
        ) {
            DeviceMenu(
                selection: router.systemOutputUID,
                devices: router.devices,
                includeFollowSystem: false,
                currentName: router.systemOutputUID.map(router.deviceName) ?? "None",
                currentConnected: true
            ) { uid in if let uid { router.setSystemOutput(uid) } }
        }
    }

    // MARK: Apps

    private struct Entry: Identifiable {
        let bundleID: String
        let app: AudioApp?
        var id: String { bundleID }
    }

    private var entries: (primary: [Entry], rest: [Entry]) {
        var primary: [Entry] = []
        var rest: [Entry] = []
        for app in router.apps where app.isRegularApp || app.isPlaying || router.routes[app.bundleID] != nil {
            let entry = Entry(bundleID: app.bundleID, app: app)
            if app.isPlaying || router.routes[app.bundleID] != nil { primary.append(entry) } else { rest.append(entry) }
        }
        for bundleID in router.routes.keys where !router.apps.contains(where: { $0.bundleID == bundleID }) {
            primary.append(Entry(bundleID: bundleID, app: nil))
        }
        let byName = { (a: Entry, b: Entry) in
            router.appName(a.bundleID).localizedCaseInsensitiveCompare(router.appName(b.bundleID)) == .orderedAscending
        }
        return (primary.sorted(by: byName), rest.sorted(by: byName))
    }

    @ViewBuilder private var appList: some View {
        let (primary, rest) = entries
        if primary.isEmpty {
            Text("Nothing is playing. Start a video or a song and the app shows up here.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 8)
        }
        ForEach(primary) { appRow($0) }
        if !rest.isEmpty {
            Button {
                withAnimation(.snappy(duration: 0.2)) { ui.showAll.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(ui.showAll ? 90 : 0))
                    Text(ui.showAll ? "Hide quiet apps" : "\(rest.count) quiet \(rest.count == 1 ? "app" : "apps")")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16).padding(.vertical, 6)
            if ui.showAll { ForEach(rest) { appRow($0) } }
        }
    }

    private func appRow(_ entry: Entry) -> some View {
        let route = router.routes[entry.bundleID]
        let status = router.status[entry.bundleID]
        let live: Bool = { if case .routing = status { return true } else { return false } }()
        return Row(
            icon: AnyView(AppIcon(bundleID: entry.bundleID, dimmed: entry.app == nil)),
            title: router.appName(entry.bundleID),
            subtitle: AnyView(subtitle(for: entry, route: route, status: status)),
            meterKey: live ? "app:" + entry.bundleID : nil
        ) {
            DeviceMenu(
                selection: route,
                devices: router.devices,
                includeFollowSystem: true,
                currentName: route.map(router.deviceName) ?? "System output",
                currentConnected: route.map(router.isConnected) ?? true
            ) { uid in router.route(entry.bundleID, to: uid) }
        }
    }

    @ViewBuilder
    private func subtitle(for entry: Entry, route: String?, status: Router.Status?) -> some View {
        let playing = entry.app?.isPlaying == true
        switch (route, status) {
        case (nil, _):
            Text(playing ? "Playing on system output" : "Follows system output")
        case (Router.allOutputs?, .routing(_, let outputs)?):
            Text(outputs == 1 ? "On 1 output" : playing ? "On \(outputs) outputs, in sync" : "Ready · \(outputs) outputs")
        case (_, .routing?):
            if Browsers.contains(entry.bundleID) {
                HStack(spacing: 4) {
                    Text("Video may lag a little.")
                    Button("Fix") { router.promoteToSystemOutput(entry.bundleID) }
                        .buttonStyle(.link)
                        .help("Make \(router.deviceName(route!)) the system output, so the browser keeps lip-sync")
                }
            } else {
                Text(playing ? "Playing here" : "Ready, plays here")
            }
        case (_, .direct?):
            Text("Same as system output")
        case (let uid?, .waitingForDevice?):
            Text("\(router.deviceName(uid)) not connected · on system output")
        case (_, .waitingForApp?):
            Text("Not running · routes when it opens")
        case (_, .needsPermission?):
            Text("Waiting for permission")
        case (_, .failed(let message)?):
            Text(message).foregroundStyle(.red)
        default:
            Text(" ")
        }
    }

    // MARK: Outputs

    @ViewBuilder private var outputs: some View {
        if router.devices.isEmpty {
            Text("No outputs connected.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 8)
        }
        // System output first, then the order macOS lists them in.
        let ordered = router.devices.filter { $0.uid == router.systemOutputUID }
            + router.devices.filter { $0.uid != router.systemOutputUID }
        ForEach(ordered) { device in
            OutputStrip(
                device: device,
                volume: router.volumes[device.uid],
                isSystemOutput: device.uid == router.systemOutputUID,
                setVolume: { router.setVolume(device.uid, $0) },
                toggleMute: { router.toggleMute(device.uid) }
            )
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            LoginToggle()
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .keyboardShortcut("q")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

// MARK: - Pieces

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 2)
    }
}

private struct Rule: View {
    var body: some View {
        Divider().padding(.horizontal, 12).padding(.top, 8)
    }
}

private struct Row<Trailing: View>: View {
    let icon: AnyView
    let title: String
    let subtitle: AnyView
    let meterKey: String?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13)).lineLimit(1)
                subtitle
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let meterKey { LiveMeter(key: meterKey, style: .compact) }
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 5)
    }
}

private struct SymbolTile: View {
    let symbol: String
    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.secondary.opacity(0.14))
            .overlay(Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary))
            .frame(width: 24, height: 24)
    }
}

private struct AppIcon: View {
    let bundleID: String
    let dimmed: Bool

    private static var cache: [String: NSImage] = [:]

    var body: some View {
        Group {
            if let image = Self.icon(bundleID) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                SymbolTile(symbol: "app")
            }
        }
        .opacity(dimmed ? 0.45 : 1)
    }

    private static func icon(_ bundleID: String) -> NSImage? {
        if let cached = cache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = image
        return image
    }
}

private struct DeviceMenu: View {
    let selection: String?
    let devices: [OutputDevice]
    let includeFollowSystem: Bool
    let currentName: String
    let currentConnected: Bool
    let choose: (String?) -> Void

    var body: some View {
        Menu {
            if includeFollowSystem {
                Toggle("System output", isOn: binding(nil))
                Toggle(isOn: binding(Router.allOutputs)) {
                    Label("All outputs", systemImage: "hifispeaker.2")
                }
                Divider()
            }
            let bluetooth = devices.filter { $0.kind == .bluetooth }
            let other = devices.filter { $0.kind != .bluetooth }
            if !bluetooth.isEmpty {
                Section("Bluetooth") { ForEach(bluetooth) { item($0) } }
            }
            if !other.isEmpty {
                Section(bluetooth.isEmpty ? "Outputs" : "Other outputs") { ForEach(other) { item($0) } }
            }
            if let selection, !devices.contains(where: { $0.uid == selection }) {
                Divider()
                Text("\(currentName) (not connected)")
            }
        } label: {
            Text(currentName)
                .foregroundStyle(currentConnected ? .primary : .secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(maxWidth: 150, alignment: .trailing)
        .font(.system(size: 12))
    }

    private func item(_ device: OutputDevice) -> some View {
        Toggle(isOn: binding(device.uid)) {
            Label(device.name, systemImage: device.symbol)
        }
    }

    private func binding(_ uid: String?) -> Binding<Bool> {
        Binding(get: { selection == uid }, set: { if $0 { choose(uid) } })
    }
}

/// The macOS 27 SDK implements `@State` as a macro whose plugin ships only with Xcode, so this
/// app keeps view state in small observable objects to build with the Command Line Tools alone.
final class PanelUI: ObservableObject {
    @Published var showAll = false
    var visible = false
}

private final class LoginItem: ObservableObject {
    @Published var enabled = SMAppService.mainApp.status == .enabled
}

private struct LoginToggle: View {
    @StateObject private var item = LoginItem()

    var body: some View {
        Toggle("Open at login", isOn: Binding(
            get: { item.enabled },
            set: { on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    log.error("login item: \(error.localizedDescription, privacy: .public)")
                }
                item.enabled = SMAppService.mainApp.status == .enabled
            }
        ))
        .toggleStyle(.checkbox)
        .font(.system(size: 12))
    }
}

/// Browsers sync video to the latency of the device they think they play on. Routed, they
/// can't know the Bluetooth delay, so the row offers to make the device the system output.
enum Browsers {
    static let ids: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
        "org.chromium.Chromium", "app.zen-browser.zen",
    ]
    static func contains(_ bundleID: String) -> Bool { ids.contains(bundleID) }
}
