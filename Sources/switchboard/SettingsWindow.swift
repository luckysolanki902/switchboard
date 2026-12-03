import AppKit
import SwiftUI
import SwitchboardCore

final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: SettingsModel

    init(store: ConfigStore, onChange: @escaping () -> Void) {
        model = SettingsModel(store: store, onChange: onChange)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Switchboard Profiles"
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SwitchboardProfiles")
        window.delegate = self
    }

    func present() {
        model.reload()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { NSApp.setActivationPolicy(.accessory) }
}

final class SettingsModel: ObservableObject {
    let store: ConfigStore
    let onChange: () -> Void
    @Published var config = Config()
    @Published var selection: String?
    @Published var errorMessage: String?
    @Published var busy = false

    init(store: ConfigStore, onChange: @escaping () -> Void) {
        self.store = store
        self.onChange = onChange
    }

    func reload() {
        do {
            config = try store.load()
            if selection == nil || !config.profiles.contains(where: { $0.id == selection }) { selection = config.profiles.first?.id }
        } catch { errorMessage = error.localizedDescription }
    }

    private func perform(_ work: () throws -> Void) {
        do { try work(); onChange() } catch { errorMessage = error.localizedDescription }
        reload()
    }

    func save(_ p: Profile) {
        perform {
            config = try store.update { c in
                guard let i = c.profiles.firstIndex(where: { $0.id == p.id }) else { throw SwitchboardError("That profile was removed.") }
                c.profiles[i] = p
            }
            try LauncherBuilder.sync(for: p, paths: store.paths, executable: Exec.currentExecutable())
        }
    }

    func add(app: AppKind, name: String) {
        perform {
            var created: Profile?
            try store.update { c in
                ProfileOps.bootstrap(&c)
                let look = ProfileOps.suggestedAppearance(for: app, in: c)
                let p = Profile(id: ProfileOps.newID(), app: app, name: name.trimmingCharacters(in: .whitespaces), color: look.color, symbol: look.symbol)
                try Validator.validate(p)
                c.profiles.append(p)
                created = p
            }
            if let p = created {
                try ProfileOps.prepareFolders(for: p, paths: store.paths)
                try LauncherBuilder.sync(for: p, paths: store.paths, executable: Exec.currentExecutable())
                selection = p.id
            }
        }
    }

    func remove(_ p: Profile, deleteData: Bool) {
        perform {
            if deleteData, InstanceFinder.scan(p.app, config: config, paths: store.paths).byProfile[p.id] != nil {
                throw SwitchboardError("Quit \(p.launcherName) before deleting its data.")
            }
            try store.update { $0.profiles.removeAll { $0.id == p.id } }
            LauncherBuilder.remove(profileID: p.id, paths: store.paths)
            if deleteData { try ProfileOps.deleteData(for: p, paths: store.paths) }
            selection = nil
        }
    }

    func open(_ p: Profile) {
        DesktopLauncher.open(p, config: config, paths: store.paths) { [weak self] error in
            DispatchQueue.main.async { if let error { self?.errorMessage = error.localizedDescription } }
        }
    }

    func reveal(_ p: Profile) {
        NSWorkspace.shared.activateFileViewerSelecting([p.isDefault ? store.paths.effectiveAccountHome(p) : store.paths.profileDir(p.id)])
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var addingApp: AppKind?

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                ForEach(AppKind.allCases, id: \.self) { app in
                    Section(app.displayName) {
                        ForEach(model.config.profiles(for: app)) { p in
                            HStack {
                                Image(nsImage: IconRenderer.image(color: p.color, symbol: p.symbol, badge: nil, size: 22))
                                Text(p.name)
                            }
                            .tag(p.id)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .toolbar {
                Menu {
                    ForEach(AppKind.allCases, id: \.self) { app in Button("New \(app.displayName) Profile…") { addingApp = app } }
                } label: { Label("Add", systemImage: "plus") }
            }
        } detail: {
            if let id = model.selection, let p = model.config.profiles.first(where: { $0.id == id }) {
                ProfileEditor(model: model, original: p).id(p.id)
            } else {
                Text("Select a profile, or add one with +").foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 680, minHeight: 460)
        .sheet(item: $addingApp) { app in AddProfileSheet(app: app) { name in model.add(app: app, name: name) } }
        .alert("Switchboard", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
    }
}

extension AppKind: Identifiable { public var id: String { rawValue } }

struct AddProfileSheet: View {
    let app: AppKind
    let create: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New \(app.displayName) profile").font(.headline)
            TextField("Name, e.g. Work", text: $name).textFieldStyle(.roundedBorder).frame(width: 280)
            Text("It gets its own sign-in, chats and settings. Sign in after you open it.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create(name); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}

struct ProfileEditor: View {
    @ObservedObject var model: SettingsModel
    let original: Profile
    @State private var draft: Profile
    @State private var aliasText: String
    @State private var confirmRemove = false

    init(model: SettingsModel, original: Profile) {
        self.model = model
        self.original = original
        _draft = State(initialValue: original)
        _aliasText = State(initialValue: original.alias ?? "")
    }

    private var colorBinding: Binding<Color> {
        Binding(get: { Color(nsColor: IconRenderer.color(fromHex: draft.color)) },
                set: { draft.color = IconRenderer.hex(from: NSColor($0)) })
    }

    private var edited: Profile {
        var p = draft
        let a = aliasText.trimmingCharacters(in: .whitespaces)
        p.alias = a.isEmpty ? nil : a
        p.name = p.name.trimmingCharacters(in: .whitespaces)
        return p
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: IconRenderer.image(color: draft.color, symbol: draft.symbol, badge: draft.app, size: 72))
                    VStack(alignment: .leading) {
                        Text(edited.launcherName).font(.title2.bold())
                        Text(draft.isDefault ? "Original \(draft.app.displayName) account" : draft.adoptedFolder.map { "Uses ~/\($0)" } ?? "Separate account · \(draft.id)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Appearance") {
                TextField("Name", text: $draft.name)
                ColorPicker("Color", selection: colorBinding, supportsOpacity: false)
                HStack(spacing: 6) {
                    ForEach(Validator.namedColors.sorted(by: { $0.key < $1.key }), id: \.key) { _, hex in
                        Circle().fill(Color(nsColor: IconRenderer.color(fromHex: hex)))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(draft.color == hex ? Color.primary : .clear, lineWidth: 2))
                            .onTapGesture { draft.color = hex }
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30)), count: 11), spacing: 6) {
                    ForEach(SymbolCatalog.all, id: \.self) { s in
                        Image(systemName: s)
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 6).fill(draft.symbol == s ? Color.accentColor.opacity(0.25) : .clear))
                            .onTapGesture { draft.symbol = s }
                            .help(s)
                    }
                }
            }
            Section("Terminal") {
                TextField("Shortcut command (optional)", text: $aliasText, prompt: Text("\(draft.app.rawValue)-\(draft.name.lowercased().filter { $0.isLetter || $0.isNumber })"))
                Text("After you add eval \"$(switchboard shell-init)\" to ~/.zshrc, this command runs \(draft.app.cliCommand) as this profile.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Save") { model.save(edited) }.keyboardShortcut("s").disabled(edited == original)
                    Button("Open \(draft.app.displayName)") { model.open(original) }
                    Button("Show Data in Finder") { model.reveal(original) }
                    Spacer()
                    Button("Remove…", role: .destructive) { confirmRemove = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(original.launcherName)?", isPresented: $confirmRemove) {
            Button("Remove, Keep Data") { model.remove(original, deleteData: false) }
            if !original.isDefault {
                Button(original.adoptedFolder == nil ? "Remove and Delete Sign-in, Chats and Settings" : "Remove and Delete Desktop Data (keeps ~/\(original.adoptedFolder!))", role: .destructive) { model.remove(original, deleteData: true) }
            }
        } message: {
            Text(original.isDefault ? "The original account's data is never deleted." : "Deleting data can't be undone.")
        }
    }
}
