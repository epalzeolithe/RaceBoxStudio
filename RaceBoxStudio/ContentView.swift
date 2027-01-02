import SwiftUI
import CoreBluetooth
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// Volets affichés dans la barre latérale.
private enum Pane: Hashable, CaseIterable {
    case connection, device, live, recording, data, settings, explorer, csvViewer, gpxViewer, fusionViewer, rbxViewer

    var title: String {
        switch self {
        case .data: "Données"
        case .connection: "Connexion"
        case .device: "Boîtier"
        case .live: "Temps réel"
        case .recording: "Enregistrement"
        case .settings: "Réglages"
        case .csvViewer: "Visionneuse CSV"
        case .gpxViewer: "Trajectoire GPX"
        case .fusionViewer: "Fusion GNSS / IMU"
        case .rbxViewer: "Trames RBX"
        case .explorer: "Explorer"
        }
    }

    var systemImage: String {
        switch self {
        case .data: "tray.full"
        case .connection: "antenna.radiowaves.left.and.right"
        case .device: "cpu"
        case .live: "gauge.with.dots.needle.67percent"
        case .recording: "record.circle"
        case .settings: "gearshape"
        case .csvViewer: "chart.xyaxis.line"
        case .gpxViewer: "rotate.3d"
        case .fusionViewer: "airplane"
        case .rbxViewer: "waveform.path.ecg.rectangle"
        case .explorer: "folder"
        }
    }
}

struct ContentView: View {
    @State private var link = RaceBoxLink()
    @State private var pane: Pane? = ContentView.initialPane
    @State private var viewers = ViewerStore()
    #if os(iOS)
    @State private var wasInBackground = false
    #endif
    @Environment(\.scenePhase) private var scenePhase

    /// Sur iPhone, une sélection ouvrirait directement son volet : aucune, pour rester sur la page principale.
    private static var initialPane: Pane? {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone { return nil }
        #endif
        return .connection
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(link: link, selection: $pane)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            VStack(spacing: 0) {
                NavigationStack {
                    detail
                        .navigationTitle(pane?.title ?? "RaceBoxStudio")
                        #if os(macOS)
                        .navigationSubtitle("Build \(BuildNumber.current)")
                        #endif
                }
                ConsoleView(link: link)
            }
        }
        .onOpenURL { handle($0) }
        // Une fois connecté on passe au boîtier ; à la déconnexion on revient à la connexion.
        // Vibration (iPhone) au démarrage et à l'arrêt de l'enregistrement, quelle qu'en soit l'origine.
        .sensoryFeedback(trigger: link.recordingStatus?.isRecording) { old, new in
            switch (old, new) {
            case (false, true): .start
            case (true, false): .stop
            default: nil
            }
        }
        .onChange(of: link.state) { _, new in
            // On ne sort pas l'utilisateur d'une visionneuse, des réglages ou de la page principale (iPhone).
            switch new {
            case .connected where pane == .connection: pane = .device
            case .disconnected where [.device, .live, .recording].contains(pane): pane = .connection
            default: break
            }
        }
        #if os(iOS)
        // Sur iOS, « quitter » = passer en arrière-plan : on libère le boîtier, puis on le retrouve au retour.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasInBackground = true
                // On ne coupe pas un téléchargement ou un effacement en cours.
                if link.disconnectOnQuit, !link.isDownloading, link.eraseProgress == nil { link.disconnect() }
            case .active:
                // Seulement au retour d'un passage en arrière-plan : jamais au lancement de l'app.
                if wasInBackground, link.autoConnect, link.state == .disconnected { link.startScanning() }
                wasInBackground = false
            default:
                break
            }
        }
        // Le verrouillage automatique suspendrait l'app, donc le transfert : l'écran reste allumé pendant ce temps.
        .onChange(of: link.isDownloading || link.eraseProgress != nil) { _, isTransferring in
            UIApplication.shared.isIdleTimerDisabled = isTransferring
        }
        #endif
        .alert("Fichier illisible", isPresented: Binding(get: { viewers.errorMessage != nil },
                                                         set: { if !$0 { viewers.errorMessage = nil } }),
               presenting: viewers.errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert("Erreur", isPresented: Binding(get: { link.errorMessage != nil },
                                              set: { if !$0 { link.errorMessage = nil } }),
               presenting: link.errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    /// Lancement par URL : `raceboxstudio://<action>`.
    /// Volets : `device`, `live`, `recording`, `data`, `settings`, `explorer`, `csv`, `gpx`, `fusion`, `rbx`.
    /// Actions : `connect` (recherche puis connexion), `scan`, `disconnect`.
    /// Fichier : `open?file=<nom>` (dans Documents/RaceBoxStudio, .csv, .gpx, .fgpx ou .rbx).
    /// Un fichier ouvert depuis l'extérieur (URL de fichier) s'ouvre dans la visionneuse correspondante.
    private func handle(_ url: URL) {
        if url.isFileURL {
            open(file: url)
            return
        }
        guard url.scheme?.lowercased() == "raceboxstudio" else { return }
        let command = (url.host(percentEncoded: false) ?? url.pathComponents.dropFirst().first ?? "").lowercased()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch command {
        case "connect", "scan":
            pane = .connection
            if link.state == .disconnected, !link.isScanning { link.startScanning() }
        case "disconnect": link.disconnect()
        case "open":
            // Un nom seul : on n'ouvre que des fichiers de l'archive.
            guard let name = query.first(where: { $0.name == "file" })?.value else { return }
            Task {
                // Accès au dossier hors du fil principal (autorisation Documents, iCloud).
                let file = await Task.detached { () -> URL? in
                    guard let folder = try? SessionArchive.folder() else { return nil }
                    let file = folder.appending(path: (name as NSString).lastPathComponent)
                    return FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
                }.value
                guard let file else {
                    viewers.errorMessage = "Fichier introuvable dans Documents/RaceBoxStudio : \(name)"
                    return
                }
                open(file: file)
            }
        case "device": pane = .device
        case "live": pane = .live
        case "recording": pane = .recording
        case "data": pane = .data
        case "settings": pane = .settings
        case "explorer": pane = .explorer
        case "csv": pane = .csvViewer
        case "gpx": pane = .gpxViewer
        case "fusion": pane = .fusionViewer
        case "rbx": pane = .rbxViewer
        default: viewers.errorMessage = "Commande inconnue : \(url.absoluteString)"
        }
    }

    private func open(file: URL) {
        Task {
            switch file.pathExtension.lowercased() {
            case "csv": await viewers.openCSV(file); pane = .csvViewer
            case "gpx": await viewers.openGPX(file); pane = .gpxViewer
            case "fgpx": await viewers.openFGPX(file); pane = .fusionViewer
            case "rbx": await viewers.openRBX(file); pane = .rbxViewer
            default: viewers.errorMessage = "Type de fichier non pris en charge : \(file.lastPathComponent)"
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .connection, nil:
            ConnectionPane(link: link)
        case .settings:
            SettingsPane(link: link)
        case .data:
            // Les sessions restent en mémoire : le volet reste utilisable sans boîtier connecté.
            DataTab(link: link)
        case .csvViewer:
            CSVViewerPane(store: viewers, sessions: link.sessions)
        case .gpxViewer:
            GPXViewerPane(store: viewers, sessions: link.sessions)
        case .fusionViewer:
            FusionViewerPane(store: viewers, sessions: link.sessions)
        case .rbxViewer:
            RBXViewerPane(store: viewers)
        case .explorer:
            ArchiveExplorerPane(archiveRevision: link.archiveRevision) { url, target in
                Task {
                    switch target {
                    case .csv:
                        await viewers.openCSV(url)
                        pane = .csvViewer
                    case .gpx:
                        await viewers.openGPX(url)
                        pane = .gpxViewer
                    case .fusion:
                        await viewers.openCSV(url)
                        pane = .fusionViewer
                    case .fgpx:
                        await viewers.openFGPX(url)
                        pane = .fusionViewer
                    case .rbx:
                        await viewers.openRBX(url)
                        pane = .rbxViewer
                    }
                }
            }
        case .device, .live, .recording:
            if link.state != .connected {
                ContentUnavailableView("Aucun boîtier connecté",
                                       systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("Connecte un RaceBox depuis le volet Connexion."))
            } else if pane == .device {
                DeviceTab(link: link)
            } else if pane == .live {
                LiveTab(link: link)
            } else if link.supportsRecording {
                RecordingTab(link: link)
            } else {
                ContentUnavailableView("Enregistrement non disponible",
                                       systemImage: "record.circle",
                                       description: Text("Seuls les RaceBox Mini S et Micro enregistrent en autonome."))
            }
        }
    }
}

// MARK: - Barre latérale

private struct SidebarView: View {
    let link: RaceBoxLink
    @Binding var selection: Pane?

    var body: some View {
        List(selection: $selection) {
            // `tag` plutôt que NavigationLink : le bouton de droite reste cliquable sans sélectionner la ligne.
            VStack(alignment: .leading, spacing: 2) {
                connectionButton
                // Sur sa propre ligne : toute la largeur, sinon le % de batterie est tronqué sur iPad.
                Text(connectionSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .tag(Pane.connection)
            Section(link.deviceName ?? "Boîtier") {
                ForEach([Pane.device, .live, .recording, .data], id: \.self) { pane in
                    NavigationLink(value: pane) {
                        Label(pane.title, systemImage: pane.systemImage)
                    }
                    .disabled(!isAvailable(pane))
                }
            }
            if link.state == .connected, link.supportsRecording {
                Section("Statut") {
                    RecordingStatusCard(link: link)
                }
            }
            // Visionneuses : utilisables sans boîtier connecté.
            Section("Fichiers") {
                ForEach([Pane.explorer, .csvViewer, .gpxViewer, .fusionViewer, .rbxViewer], id: \.self) { pane in
                    NavigationLink(value: pane) {
                        Label(pane.title, systemImage: pane.systemImage)
                    }
                }
            }
        }
        .navigationTitle("RaceBoxStudio")
        // Suivi de la mémoire : toutes les 15 s pendant un enregistrement, sinon toutes les minutes
        // (un Micro peut démarrer avec son bouton).
        .task(id: link.state == .connected) {
            while link.state == .connected, !Task.isCancelled {
                let interval: Duration = link.recordingStatus?.isRecording == true ? .seconds(15) : .seconds(60)
                try? await Task.sleep(for: interval)
                await link.pollRecordingStatus()
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    selection = .settings
                } label: {
                    Image(systemName: selection == .settings ? "gearshape.fill" : "gearshape")
                        .font(.title3)
                        .foregroundStyle(selection == .settings ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("Réglages")
                .accessibilityLabel("Réglages")
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    /// Action principale selon l'état : connecter, rechercher, arrêter la recherche ou déconnecter.
    private func action(_ title: String, _ icon: String, tint: Color, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 16, height: 16)
                Text(title)
            }
            .lineLimit(1)
        }
        .buttonStyle(RecordButtonStyle(isRecording: false, tint: tint))
    }

    @ViewBuilder private var connectionButton: some View {
        switch link.state {
        case .connecting:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        case .connected:
            action("Déconnecter", "bolt.slash", tint: .black) { link.disconnect() }
        case .disconnected:
            // Le RaceBox au meilleur signal, s'il y en a un à portée.
            if let nearest = link.devices.filter(\.isRaceBox).max(by: { $0.rssi < $1.rssi }) {
                action("Connecter", "bolt.fill", tint: .green) { Task { await link.connect(nearest) } }
                    .help("Se connecter à \(nearest.name)")
            } else if link.isScanning {
                action("Arrêter", "stop.circle", tint: .gray) { link.stopScanning() }
            } else {
                action("Rechercher", "magnifyingglass", tint: .accentColor) { link.startScanning() }
                    .disabled(link.bluetoothState != .poweredOn)
            }
        }
    }

    private func isAvailable(_ pane: Pane) -> Bool {
        if pane == .data { return true }
        guard link.state == .connected else { return false }
        return pane != .recording || link.supportsRecording
    }

    private var connectionSummary: String {
        switch link.state {
        case .connected:
            if case .battery(let percent, _) = link.power { return "Connecté · \(percent) %" }
            return "Connecté"
        case .connecting: return "Connexion…"
        case .disconnected: return link.isScanning ? "Recherche…" : "Déconnecté"
        }
    }
}

// MARK: - Statut d'enregistrement

/// Carte de la barre latérale : enregistrement en cours ou non, et place restante.
private struct RecordingStatusCard: View {
    let link: RaceBoxLink

    @State private var confirmErase = false

    private enum Activity {
        case recording, paused, stopped, unknown

        var title: String {
            switch self {
            case .recording: "Enregistrement"
            case .paused: "En pause"
            case .stopped: "À l'arrêt"
            case .unknown: "État inconnu"
            }
        }
        var symbol: String {
            switch self {
            case .recording: "record.circle.fill"
            case .paused: "pause.circle.fill"
            case .stopped: "stop.circle"
            case .unknown: "questionmark.circle"
            }
        }
        var color: Color {
            switch self {
            case .recording: .red
            case .paused: .orange
            case .stopped, .unknown: .secondary
            }
        }
    }

    private var activity: Activity {
        guard let status = link.recordingStatus else { return .unknown }
        guard status.isRecording else { return .stopped }
        return link.recordingState == .paused ? .paused : .recording
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: activity.symbol)
                    .font(.title2)
                    .foregroundStyle(activity.color)
                    .symbolEffect(.pulse, options: .repeating, isActive: activity == .recording)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(activity.title).font(.headline)
                        if activity == .recording {
                            Text("REC")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.red, in: .capsule)
                        }
                    }
                    if activity == .paused {
                        Text("Filtre d'arrêt ou de fix actif").font(.caption).foregroundStyle(.secondary)
                    } else if let settings = link.recordingSettings, activity == .recording {
                        Text("\(settings.dataRate.hertz) Hz").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if link.recordingStatus?.isLocked == true {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Mémoire verrouillée")
                }
            }

            if let status = link.recordingStatus, status.memorySize > 0 {
                let free = max(status.memorySize - status.storedMessages, 0)
                let freeRatio = Double(free) / Double(status.memorySize)
                let hertz = link.recordingSettings?.dataRate.hertz ?? 25
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Place libre").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(freeRatio.formatted(.percent.precision(.fractionLength(0))))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(memoryColor(freeRatio))
                    }
                    ProgressView(value: 1 - freeRatio)
                        .tint(memoryColor(freeRatio))
                    Text("\(status.storedMessages.formatted()) / \(status.memorySize.formatted()) messages enregistrés")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text("≈ \(durationText(status.remainingTime(hertz: hertz))) à \(hertz) Hz")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .monospacedDigit()
            }

            recordingButton
            downloadButton
            eraseButton
        }
        .padding(.vertical, 4)
    }

    /// Lance (ou annule) le téléchargement de la mémoire ; le pourcentage d'avancement s'affiche dessous.
    @ViewBuilder private var downloadButton: some View {
        let isDownloading = link.isDownloading
        Button {
            Task {
                if isDownloading {
                    await link.cancelDownload()
                } else {
                    await link.downloadRecording()
                }
            }
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    if isDownloading {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "arrow.down.circle")
                    }
                }
                .frame(width: 16, height: 16)
                Text(isDownloading ? "Annuler" : "Télécharger")
            }
        }
        .buttonStyle(RecordButtonStyle(isRecording: false, tint: .accentColor))
        .help(isDownloading ? "Annuler le téléchargement" : "Télécharger la mémoire du boîtier")
        .disabled(!link.supportsRecording || (link.isBusy && !isDownloading))
        .animation(.snappy, value: isDownloading)

        if isDownloading {
            let expected = max(link.downloadExpected, 1)
            let ratio = Double(min(link.downloadedCount, expected)) / Double(expected)
            PercentBar(ratio: ratio, label: "Téléchargement")
        }
    }

    /// Efface la mémoire du boîtier, après confirmation ; pendant l'effacement, devient « Interrompre » avec sa progression.
    @ViewBuilder private var eraseButton: some View {
        let progress = link.eraseProgress
        Button {
            if progress != nil {
                Task { await link.cancelErase() }
            } else {
                confirmErase = true
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: progress != nil ? "xmark.circle" : "trash")
                    .frame(width: 16, height: 16)
                Text(progress != nil ? "Interrompre" : "Effacer")
            }
        }
        .buttonStyle(RecordButtonStyle(isRecording: false, tint: .black))
        .help(link.recordingStatus?.isRecording == true ? "Arrête l'enregistrement avant d'effacer la mémoire"
                                                        : "Efface toute la mémoire du boîtier (confirmation demandée)")
        .disabled(progress == nil && (!link.supportsRecording || link.isBusy || link.isDownloading
                                      || link.recordingStatus?.isRecording == true))
        .animation(.snappy, value: progress != nil)
        .confirmationDialog("Effacer toute la mémoire du boîtier ?", isPresented: $confirmErase) {
            Button("Effacer", role: .destructive) { Task { await link.eraseMemory() } }
        } message: {
            Text("Les enregistrements non téléchargés seront perdus. L'opération peut durer quelques minutes.")
        }
        if let progress {
            PercentBar(ratio: Double(progress) / 100, label: "Effacement")
        }
    }

    /// Démarre avec la dernière configuration connue du boîtier (réglable dans le volet Enregistrement).
    @ViewBuilder private var recordingButton: some View {
        let isRecording = link.recordingStatus?.isRecording == true
        let settings = link.recordingSettings ?? .aerobatics
        Button {
            Task {
                if isRecording {
                    await link.stopRecording()
                } else {
                    await link.startRecording(settings)
                }
            }
        } label: {
            RecordButtonLabel(isRecording: isRecording, isBusy: link.isBusy)
        }
        .buttonStyle(RecordButtonStyle(isRecording: isRecording))
        .help(isRecording ? "Arrêter l'enregistrement autonome" : "Démarre avec : \(settings.summary)")
        .disabled(link.isBusy || link.recordingStatus == nil || link.recordingStatus?.isLocked == true)
        .animation(.snappy, value: isRecording)
    }

    private func memoryColor(_ freeRatio: Double) -> Color {
        switch freeRatio {
        case ..<0.1: .red
        case ..<0.25: .orange
        default: .green
        }
    }
}

/// Pastille « enregistrer » (rond dans un anneau) ou « arrêter » (carré), façon magnétoscope.
private struct RecordButtonLabel: View {
    let isRecording: Bool
    let isBusy: Bool

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if isBusy {
                    ProgressView().controlSize(.small).tint(.white)
                } else if isRecording {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(.white)
                        .frame(width: 10, height: 10)
                } else {
                    Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1.5)
                    Circle().fill(.white).padding(4)
                }
            }
            .frame(width: 16, height: 16)
            Text(isRecording ? "Arrêter" : "Enregistrer")
                .contentTransition(.interpolate)
        }
    }
}

/// Barre de progression arrondie, pourcentage affiché dessus (blanc à liseré sombre : lisible sur tous les fonds).
private struct PercentBar: View {
    let ratio: Double
    let label: String

    var body: some View {
        ProgressView(value: min(max(ratio, 0), 1))
            .progressViewStyle(.linear)
            .tint(.accentColor)
            .scaleEffect(x: 1, y: 3.2, anchor: .center)
            .frame(height: 18)
            .clipShape(.capsule)
            .overlay {
                Text(ratio.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 1.5)
                    .shadow(color: .black.opacity(0.5), radius: 0.5)
            }
            .animation(.linear(duration: 0.2), value: ratio)
            .accessibilityLabel(label)
            .accessibilityValue(ratio.formatted(.percent.precision(.fractionLength(0))))
    }
}

private struct RecordButtonStyle: ButtonStyle {
    let isRecording: Bool
    /// Couleur imposée (ex. bouton de téléchargement) ; sinon rouge, ou gris foncé pendant l'enregistrement.
    var tint: Color? = nil
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = tint ?? (isRecording ? Color(white: 0.22) : Color.red)
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(fill.gradient, in: .capsule)
            .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 1))
            .shadow(color: fill.opacity(isEnabled ? 0.35 : 0), radius: 4, y: 2)
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .contentShape(.capsule)
    }
}

// MARK: - Console

/// Journal des échanges, visible sous tous les volets et repliable.
private struct ConsoleView: View {
    let link: RaceBoxLink
    /// Repliée par défaut sur iPhone, où la place manque.
    @AppStorage("consoleExpanded") private var isExpanded = ConsoleView.expandedByDefault

    private static var expandedByDefault: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom != .phone
        #else
        true
        #endif
    }
    @State private var scrollPosition = ScrollPosition(edge: .bottom)

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Button {
                    withAnimation(.snappy) { isExpanded.toggle() }
                } label: {
                    Label("Console", systemImage: isExpanded ? "chevron.down" : "chevron.up")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.plain)
                Text("\(link.log.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if isExpanded {
                    Button("Effacer", systemImage: "trash") { link.clearLog() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(link.log.isEmpty)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            if isExpanded {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(link.log) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.date.formatted(date: .omitted, time: .standard))
                                    .foregroundStyle(.secondary)
                                Text(entry.text)
                                    .foregroundStyle(entry.text.hasPrefix("→") ? Color.secondary : Color.primary)
                            }
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .frame(height: 160)
                .scrollPosition($scrollPosition)
                // Ouvre la console sur les derniers messages…
                .defaultScrollAnchor(.bottom)
                // …et y redescend à chaque nouveau message (une fois la ligne mise en page).
                .onChange(of: link.log.last?.id) {
                    Task { withAnimation(.easeOut(duration: 0.15)) { scrollPosition.scrollTo(edge: .bottom) } }
                }
            }
        }
        .background(.bar)
    }
}

// MARK: - Volet Réglages

private struct SettingsPane: View {
    @Bindable var link: RaceBoxLink

    var body: some View {
        Form {
            Section {
                Toggle("Connexion automatique", isOn: $link.autoConnect)
                Toggle(disconnectLabel, isOn: $link.disconnectOnQuit)
            } header: {
                Text("Connexion")
            } footer: {
                Text("La connexion automatique choisit le premier boîtier dont le nom commence par « RaceBox » "
                     + "pendant une recherche lancée avec « Rechercher » (ou au retour dans l'app sur iPhone / iPad) ; "
                     + "rien ne démarre tout seul au lancement. "
                     + "Se déconnecter libère le boîtier pour un autre appareil ; un enregistrement autonome en cours continue.")
            }
        }
        .formStyle(.grouped)
    }

    private var disconnectLabel: String {
        #if os(macOS)
        "Déconnecter en quittant l'app"
        #else
        "Déconnecter quand l'app passe en arrière-plan"
        #endif
    }
}

// MARK: - Volet Connexion

private struct ConnectionPane: View {
    @Bindable var link: RaceBoxLink

    var body: some View {
        Form {
            Section("Bluetooth") {
                Text(bluetoothStatus)
                    .foregroundStyle(link.bluetoothState == .poweredOn ? Color.secondary : Color.red)
            }
            Section("Boîtiers") {
                switch link.state {
                case .connecting(let name):
                    Label("Connexion à \(name)…", systemImage: "hourglass")
                case .connected:
                    if let name = link.deviceName {
                        Label(name, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Button("Déconnecter", role: .destructive) { link.disconnect() }
                case .disconnected:
                    Toggle("Afficher tous les appareils BLE", isOn: $link.showAllDevices)
                    ForEach(link.visibleDevices) { device in
                        Button {
                            Task { await link.connect(device) }
                        } label: {
                            HStack {
                                Text(device.name)
                                Spacer()
                                if device.alreadyConnected {
                                    Text("Encore connecté · reprendre").foregroundStyle(.secondary)
                                } else {
                                    Text("\(device.rssi) dBm").foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                    }
                    if link.visibleDevices.isEmpty {
                        Text(link.isScanning ? "Recherche en cours…" : "Aucun boîtier trouvé")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if link.state == .disconnected {
                Section {
                    Text("Allume le RaceBox et ferme l'app RaceBox du téléphone : le boîtier n'accepte qu'un seul client.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            if link.state == .disconnected {
                ToolbarItem {
                    Button(link.isScanning ? "Arrêter" : "Rechercher",
                           systemImage: link.isScanning ? "stop.circle" : "dot.radiowaves.left.and.right") {
                        link.isScanning ? link.stopScanning() : link.startScanning()
                    }
                }
            }
        }
    }

    private var bluetoothStatus: String {
        switch link.bluetoothState {
        case .poweredOn: "Activé"
        case .poweredOff: "Désactivé"
        case .unauthorized: unauthorizedStatus
        case .unsupported: "Non pris en charge"
        default: "Initialisation…"
        }
    }

    private var unauthorizedStatus: String {
        #if os(macOS)
        "Non autorisé (Réglages Système > Confidentialité)"
        #else
        "Non autorisé (Réglages > Confidentialité et sécurité > Bluetooth)"
        #endif
    }
}

/// Texte court pour une durée : « 3 h 12 min ».
private func durationText(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
}

// MARK: - Volet Boîtier

private struct DeviceTab: View {
    let link: RaceBoxLink
    @State private var draft = GNSSConfig.aerobatics
    @State private var confirmApply = false

    var body: some View {
        Form {
            Section("Boîtier") {
                LabeledContent("Nom", value: link.deviceName ?? "—")
                LabeledContent("Modèle", value: link.modelNumber ?? "—")
                LabeledContent("Firmware", value: link.firmware ?? "—")
                LabeledContent("N° de série", value: link.serialNumber ?? "—")
                LabeledContent("Révision matérielle", value: link.hardwareRevision ?? "—")
            }

            PowerSection(link: link)

            Section("Configuration GNSS") {
                if let current = link.gnssConfig {
                    LabeledContent("Actuel", value: "\(DynamicModel.name(for: current.dynamicModel)) · "
                                   + "\(current.speed3D ? "vitesse 3D" : "vitesse sol") · \(current.minAccuracy) m")
                }
                Picker("Modèle dynamique", selection: $draft.dynamicModel) {
                    ForEach(DynamicModel.all) { Text($0.name).tag($0.id) }
                }
                Toggle("Vitesse 3D", isOn: $draft.speed3D)
                Stepper("Précision min. : \(draft.minAccuracy) m",
                        value: Binding(get: { Int(draft.minAccuracy) },
                                       set: { draft.minAccuracy = UInt8(clamping: $0) }),
                        in: 1...255)
                HStack {
                    Button("Lire") { Task { await link.readGNSSConfig() } }
                    Spacer()
                    Button("Appliquer au boîtier…") { confirmApply = true }
                }
                .disabled(link.isBusy)
            }

            Section("Puce GNSS") {
                if let chip = link.chipInfo {
                    LabeledContent("Logiciel", value: chip.software)
                    LabeledContent("Matériel", value: chip.hardware)
                    ForEach(chip.extensions, id: \.self) { Text($0).font(.callout.monospaced()) }
                }
                Button("Interroger la puce") { Task { await link.queryChip() } }
                    .disabled(link.isBusy)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Modifier la configuration GNSS du boîtier ?", isPresented: $confirmApply) {
            Button("Appliquer") { Task { await link.applyGNSSConfig(draft) } }
        } message: {
            Text("Le réglage est conservé après redémarrage du RaceBox.")
        }
        .onChange(of: link.gnssConfig) { _, new in
            if let new { draft = new }
        }
        .task { await link.readGNSSConfig() }
    }
}

private struct PowerSection: View {
    let link: RaceBoxLink

    var body: some View {
        Section("Alimentation") {
            switch link.power {
            case .battery(let percent, let charging):
                LabeledContent("Batterie") {
                    Label("\(percent) %" + (charging ? " · en charge" : ""), systemImage: batterySymbol(percent, charging))
                        .foregroundStyle(percent <= 10 && !charging ? Color.red : Color.primary)
                        .monospacedDigit()
                }
                LabeledContent("Autonomie estimée") {
                    if charging {
                        Text("—")
                    } else if let remaining = link.batteryTimeRemaining {
                        Text("≈ " + durationText(remaining)).monospacedDigit()
                    } else {
                        Text("Mesure en cours (après deux baisses de niveau)").foregroundStyle(.secondary)
                    }
                }
            case .inputVoltage(let volts):
                LabeledContent("Tension d'entrée", value: String(format: "%.1f V", volts))
                Text("Le RaceBox Micro n'a pas de batterie : il est alimenté par le véhicule.")
                    .font(.caption).foregroundStyle(.secondary)
            case nil:
                Text("En attente des données temps réel…").foregroundStyle(.secondary)
            }
        }
    }

    private func batterySymbol(_ percent: Int, _ charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

// MARK: - Volet Temps réel

private struct LiveTab: View {
    let link: RaceBoxLink

    var body: some View {
        Form {
            PowerSection(link: link)
            if let s = link.liveSample {
                Section("GNSS") {
                    LabeledContent("Fix") {
                        Label(fixText(s), systemImage: s.hasGoodFix ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(s.hasGoodFix ? Color.green : Color.orange)
                    }
                    LabeledContent("Satellites", value: "\(s.satellites)")
                    LabeledContent("Précision", value: String(format: "H %.1f m · V %.1f m · PDOP %.1f",
                                                               s.horizontalAccuracy, s.verticalAccuracy, s.pdop))
                    if s.hasValidPosition {
                        LabeledContent("Position", value: String(format: "%.6f, %.6f", s.latitude, s.longitude))
                        LabeledContent("Altitude", value: String(format: "%.0f m", s.altitudeMSL))
                    }
                    if let date = s.date {
                        LabeledContent("Heure UTC", value: date.formatted(date: .omitted, time: .standard))
                    }
                    LabeledContent("Fréquence reçue", value: String(format: "%.0f Hz", link.liveRate))
                }
                Section("Mouvement") {
                    LabeledContent("Vitesse", value: String(format: "%.1f km/h (± %.1f)", s.speed * 3.6, s.speedAccuracy * 3.6))
                    LabeledContent("Cap", value: String(format: "%.0f°", s.heading))
                    LabeledContent("Accélération", value: String(format: "X %+.2f · Y %+.2f · Z %+.2f g", s.gForceX, s.gForceY, s.gForceZ))
                    LabeledContent("Facteur de charge", value: String(format: "%.2f g", s.totalG))
                    LabeledContent("Rotation", value: String(format: "roulis %+.0f · tangage %+.0f · lacet %+.0f °/s",
                                                             s.rotationX, s.rotationY, s.rotationZ))
                }
                .monospacedDigit()
            } else {
                Section {
                    Text(link.isDownloading || link.eraseProgress != nil
                         ? "Flux temps réel suspendu pendant le transfert mémoire."
                         : "En attente des données temps réel…")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func fixText(_ s: RaceBoxSample) -> String {
        switch s.fixStatus {
        case 3: s.hasGoodFix ? "3D" : "3D (précision insuffisante)"
        case 2: "2D"
        default: "Pas de fix"
        }
    }
}

// MARK: - Volet Enregistrement

private struct RecordingTab: View {
    let link: RaceBoxLink
    @State private var settings = RecordingSettings.aerobatics
    private var isRecording: Bool { link.recordingStatus?.isRecording == true }
    @State private var unlockCode = ""

    /// Lie un champ UInt16 des réglages à un Stepper entier.
    private func value(_ keyPath: WritableKeyPath<RecordingSettings, UInt16>) -> Binding<Int> {
        Binding(get: { Int(settings[keyPath: keyPath]) },
                set: { settings[keyPath: keyPath] = UInt16(clamping: $0) })
    }

    private var stationaryKmh: Binding<Int> {
        Binding(get: { Int((Double(settings.stationarySpeed) * 0.0036).rounded()) },
                set: { settings.stationarySpeed = UInt16(clamping: Int((Double($0) / 0.0036).rounded())) })
    }

    var body: some View {
        Form {
            Section("Mémoire") {
                if let status = link.recordingStatus {
                    LabeledContent("Occupation", value: "\(status.storedMessages) / \(status.memorySize) messages (\(status.memoryLevel) %)")
                    ProgressView(value: Double(status.memoryLevel), total: 100)
                    LabeledContent("État", value: status.isRecording ? "Enregistrement en cours"
                                   : status.isLocked ? "Verrouillée" : "À l'arrêt")
                    LabeledContent("Autonomie mémoire à \(settings.dataRate.hertz) Hz",
                                   value: durationText(status.remainingTime(hertz: settings.dataRate.hertz)))
                    if status.isLocked {
                        HStack {
                            SecureField("Code de sécurité", text: $unlockCode)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                            Button("Déverrouiller") {
                                guard let code = UInt32(unlockCode) else { return }
                                Task { await link.unlockMemory(code: code) }
                            }
                            .disabled(UInt32(unlockCode) == nil || link.isBusy)
                        }
                    }
                }
                Button("Lire l'état") { Task { await link.readRecordingStatus() } }
                    .disabled(link.isBusy)
            }

            Section("Enregistrement autonome") {
                if let current = link.recordingSettings {
                    LabeledContent("Dernière config", value: current.summary)
                }
                Picker("Fréquence", selection: $settings.dataRate) {
                    ForEach(RecordingSettings.DataRate.ordered) { Text("\($0.hertz) Hz").tag($0) }
                }
                Toggle("Attendre le fix GNSS avant d'enregistrer", isOn: $settings.waitForFix)
                Toggle("Filtre d'arrêt (pause à l'arrêt)", isOn: $settings.stationaryFilter)
                if settings.stationaryFilter {
                    Stepper("Sous \(stationaryKmh.wrappedValue) km/h", value: stationaryKmh, in: 1...100)
                    Stepper("Pendant \(settings.stationaryInterval) s", value: value(\.stationaryInterval), in: 1...3600, step: 5)
                }
                Toggle("Filtre No-Fix (pause sans fix)", isOn: $settings.noFixFilter)
                if settings.noFixFilter {
                    Stepper("Après \(settings.noFixInterval) s sans fix", value: value(\.noFixInterval), in: 1...3600, step: 5)
                    Text("Déconseillé en voltige : un vol dos prolongé peut faire perdre le fix.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Toggle("Extinction automatique", isOn: $settings.autoShutdown)
                if settings.autoShutdown {
                    Stepper("Après \(durationText(Double(settings.shutdownInterval))) sans donnée",
                            value: value(\.shutdownInterval), in: 60...3600, step: 60)
                    Toggle("Pas d'extinction avant la première donnée", isOn: $settings.waitForDataBeforeShutdown)
                    if !settings.stationaryFilter && !settings.noFixFilter && !settings.waitForFix {
                        Text("Sans filtre ni attente de fix, l'extinction automatique ne se déclenche jamais.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Lire") { Task { await link.readRecordingSettings() } }
                    Spacer()
                    Button("Appliquer") { Task { await link.applyRecordingSettings(settings) } }
                        .disabled(!isRecording || settings == link.recordingSettings)
                        .help("Envoie ces réglages à l'enregistrement en cours (coupure d'environ 1,5 s dans les données)")
                    Button("Démarrer") { Task { await link.startRecording(settings) } }
                    Button("Arrêter") { Task { await link.stopRecording() } }
                }
                .disabled(link.isBusy)
                Text("Le boîtier ignore la configuration tant que l'enregistrement n'est pas activé : « Démarrer » l'envoie et lance "
                     + "l'enregistrement. « Appliquer » (actif pendant un enregistrement, après modification d'un réglage) "
                     + "change les réglages à chaud, avec une coupure d'environ 1,5 s dans les données.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: link.recordingSettings) { _, new in
            if let new { settings = new }
        }
        .task {
            await link.readRecordingStatus()
            await link.readRecordingSettings()
        }
    }
}

// MARK: - Volet Données

/// Téléchargement et effacement de la mémoire du boîtier, export des sessions téléchargées.
private struct DataTab: View {
    let link: RaceBoxLink
    @State private var exportFile = ExportFile(text: "")
    @State private var exportType = UTType.commaSeparatedText
    @State private var exportName = "racebox"
    @State private var showExporter = false
    @State private var confirmErase = false

    private func export(_ text: String, type: UTType, name: String) {
        exportFile = ExportFile(text: text)
        exportType = type
        exportName = name
        showExporter = true
    }

    var body: some View {
        Form {
            Section("Données enregistrées") {
                HStack {
                    Button("Télécharger la mémoire") { Task { await link.downloadRecording() } }
                        .disabled(link.state != .connected || !link.supportsRecording)
                    Spacer()
                    if link.isDownloading {
                        Button("Annuler", role: .cancel) { Task { await link.cancelDownload() } }
                    }
                }
                .disabled(link.isBusy && !link.isDownloading)
                .buttonStyle(.bordered)
                if link.isDownloading {
                    ProgressView(value: Double(min(link.downloadedCount, max(link.downloadExpected, 1))),
                                 total: Double(max(link.downloadExpected, 1))) {
                        Text("\(link.downloadedCount) / \(link.downloadExpected) échantillons reçus")
                            .font(.caption).monospacedDigit()
                    }
                }
                if !link.sessions.isEmpty {
                    Text("Sessions téléchargées : archivées automatiquement (CSV, GPX, RBX, puis fusion GNSS / IMU en .fgpx) dans Documents/RaceBoxStudio.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(link.sessions) { session in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(session.title).font(.headline)
                        Text("\(session.samples.count) échantillons · \(Int(session.duration)) s · "
                             + "vitesse max \(Int(session.maxSpeedKmh)) km/h · "
                             + String(format: "%.1f g max", session.maxG))
                            .font(.caption).foregroundStyle(.secondary)
                        if !session.pauses.isEmpty {
                            Text("\(session.pauses.count) pause(s) comblée(s) : "
                                 + "\(session.pauses.reduce(0) { $0 + $1.filledCount }) échantillons ajoutés (No-Fix ou immobilité)")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        HStack {
                            Button("Exporter CSV") {
                                export(session.csv(), type: .commaSeparatedText, name: session.fileStem + ".csv")
                            }
                            Button("Exporter GPX") {
                                export(session.gpx(), type: ExportFile.gpxType, name: session.fileStem + ".gpx")
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            Section("Effacement") {
                if let progress = link.eraseProgress {
                    ProgressView(value: Double(progress), total: 100) {
                        Text("Effacement : \(progress) %").font(.caption).monospacedDigit()
                    }
                    Button("Interrompre", role: .cancel) { Task { await link.cancelErase() } }
                } else {
                    Button("Effacer la mémoire du boîtier…", role: .destructive) { confirmErase = true }
                        .disabled(link.state != .connected || !link.supportsRecording || link.isBusy)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Effacer toute la mémoire du boîtier ?", isPresented: $confirmErase) {
            Button("Effacer", role: .destructive) { Task { await link.eraseMemory() } }
        } message: {
            Text("Les enregistrements non téléchargés seront perdus. L'opération peut durer quelques minutes.")
        }
        .fileExporter(isPresented: $showExporter, document: exportFile, contentType: exportType,
                      defaultFilename: exportName) { result in
            if case .failure(let error) = result { link.errorMessage = error.localizedDescription }
        }
    }
}

#Preview("Bouton d'enregistrement") {
    VStack(spacing: 12) {
        Button {} label: { RecordButtonLabel(isRecording: false, isBusy: false) }
            .buttonStyle(RecordButtonStyle(isRecording: false))
        Button {} label: { RecordButtonLabel(isRecording: true, isBusy: false) }
            .buttonStyle(RecordButtonStyle(isRecording: true))
        Button {} label: { RecordButtonLabel(isRecording: false, isBusy: true) }
            .buttonStyle(RecordButtonStyle(isRecording: false))
            .disabled(true)
    }
    .padding()
    .frame(width: 230)
}

#Preview {
    ContentView()
}
