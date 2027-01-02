import SwiftUI
import UniformTypeIdentifiers

// Visionneuse de fichiers .rbx : trames UBX brutes enregistrées au téléchargement (voir SessionArchive).

/// Une trame UBX du fichier.
nonisolated struct RBXFrame: Identifiable, Sendable {
    let id: Int
    let cls: UInt8
    let msgID: UInt8
    let payload: [UInt8]
    /// Échantillon décodé (messages de données 0xFF 0x01 / 0xFF 0x21).
    let sample: RaceBoxSample?

    var typeName: String {
        guard cls == UBX.raceBoxClass else { return String(format: "%02X %02X", cls, msgID) }
        switch msgID {
        case UBX.RaceBoxID.liveData: return "Données temps réel"
        case UBX.RaceBoxID.recordedData: return "Données enregistrées"
        case UBX.RaceBoxID.recordingStateChange: return "Changement d'état"
        case UBX.RaceBoxID.recordingStatus: return "État mémoire"
        case UBX.RaceBoxID.recordingConfig: return "Config. enregistrement"
        case UBX.RaceBoxID.gnssConfig: return "Config. GNSS"
        default: return String(format: "FF %02X", msgID)
        }
    }

    /// Trame complète, en-tête et somme de contrôle compris.
    var packet: [UInt8] { UBX.packet(cls: cls, id: msgID, payload: payload) }
    var byteCount: Int { payload.count + 8 }
}

nonisolated struct RBXDocument: Sendable {
    let name: String
    let byteCount: Int
    let frames: [RBXFrame]
    /// Octets qui n'appartiennent à aucune trame valide (corrompus ou tronqués).
    let ignoredBytes: Int

    var samples: [RaceBoxSample] { frames.compactMap(\.sample) }

    static func read(_ data: Data, name: String) -> RBXDocument {
        var parser = UBXParser()
        var frames: [RBXFrame] = []
        var used = 0
        // Par blocs : le parseur retire les octets consommés de son tampon à chaque trame.
        var offset = 0
        let chunk = 64 * 1024
        while offset < data.count {
            let end = min(offset + chunk, data.count)
            for frame in parser.feed(data.subdata(in: offset..<end)) {
                let isData = frame.cls == UBX.raceBoxClass
                    && (frame.id == UBX.RaceBoxID.recordedData || frame.id == UBX.RaceBoxID.liveData)
                frames.append(RBXFrame(id: frames.count, cls: frame.cls, msgID: frame.id, payload: frame.payload,
                                       sample: isData ? RaceBoxSample(payload: frame.payload) : nil))
                used += frame.payload.count + 8
            }
            offset = end
        }
        return RBXDocument(name: name, byteCount: data.count, frames: frames, ignoredBytes: max(data.count - used, 0))
    }
}

struct RBXViewerPane: View {
    let store: ViewerStore
    @State private var showImporter = false
    @State private var selection: Int?
    @State private var onlyData = false

    static var fileType: UTType { UTType(filenameExtension: "rbx") ?? .data }

    var body: some View {
        Group {
            if let document = store.rbx {
                content(document)
                    .navigationSubtitleIfAvailable(document.name)
            } else if store.isLoading {
                ProgressView("Lecture du fichier…")
            } else {
                ContentUnavailableView {
                    Label("Aucun fichier RBX", systemImage: "waveform.path.ecg.rectangle")
                } description: {
                    Text("Ouvre un fichier .rbx (trames brutes d'une session) ou glisse-le ici.")
                } actions: {
                    Button("Ouvrir un fichier RBX…") { showImporter = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .toolbar { Button("Ouvrir…", systemImage: "folder") { showImporter = true } }
        // `.data` : l'extension .rbx n'est déclarée dans aucun type du système.
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [Self.fileType, .data]) { result in
            if case .success(let url) = result { open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            open(url)
            return true
        }
    }

    private func open(_ url: URL) {
        selection = nil
        Task { await store.openRBX(url) }
    }

    @ViewBuilder private func content(_ document: RBXDocument) -> some View {
        let frames = onlyData ? document.frames.filter { $0.sample != nil } : document.frames
        VStack(spacing: 0) {
            summary(document)
            Divider()
            Table(frames, selection: $selection) {
                TableColumn("#") { Text($0.id.formatted(.number.grouping(.never))).monospacedDigit() }
                    .width(min: 50, ideal: 60)
                TableColumn("Type") { Text($0.typeName).lineLimit(1) }
                    .width(min: 110, ideal: 150)
                TableColumn("UTC") { Text(Self.time($0.sample)).monospacedDigit() }
                    .width(min: 90, ideal: 110)
                TableColumn("iTOW") { Text($0.sample.map { String($0.itow) } ?? "").monospacedDigit() }
                TableColumn("Fix") { Text($0.sample.map { "\($0.fixStatus) · \($0.satellites) sat" } ?? "") }
                TableColumn("Position") {
                    Text($0.sample.map { String(format: "%.6f, %.6f", $0.latitude, $0.longitude) } ?? "").monospacedDigit()
                }
                .width(min: 150, ideal: 170)
                TableColumn("Alt. m") { Text(Self.value($0.sample?.altitudeMSL, "%.1f")).monospacedDigit() }
                TableColumn("km/h") { Text(Self.value($0.sample.map { $0.speed * 3.6 }, "%.1f")).monospacedDigit() }
                TableColumn("G") { Text(Self.value($0.sample?.totalG, "%.2f")).monospacedDigit() }
                TableColumn("Octets") { Text(String($0.byteCount)).monospacedDigit() }
            }
            Divider()
            detail(frames.first { $0.id == selection })
        }
    }

    private func summary(_ document: RBXDocument) -> some View {
        let samples = document.samples
        var parts = ["\(document.frames.count) trames",
                     ByteCountFormatter.string(fromByteCount: Int64(document.byteCount), countStyle: .file)]
        if let first = samples.first, let last = samples.last {
            var delta = Int64(last.itow) - Int64(first.itow)
            if delta < 0 { delta += RaceBoxSample.weekMilliseconds }
            parts.append("durée " + Duration.seconds(Double(delta) / 1000)
                .formatted(.time(pattern: .hourMinuteSecond)))
            if let date = first.date { parts.append("début " + date.formatted(date: .abbreviated, time: .standard)) }
        }
        let other = document.frames.count - samples.count
        if other > 0 { parts.append("\(other) autre(s) message(s)") }
        if document.ignoredBytes > 0 { parts.append("\(document.ignoredBytes) octet(s) ignoré(s)") }
        return HStack {
            Text(parts.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Toggle("Données seules", isOn: $onlyData)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func detail(_ frame: RBXFrame?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let frame {
                    Text("Trame \(frame.id) · \(frame.typeName) · charge utile \(frame.payload.count) octets")
                        .font(.caption.weight(.semibold))
                    Text(frame.packet.hexString)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    if let s = frame.sample {
                        Text(Self.description(of: s))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    } else if frame.cls == UBX.raceBoxClass, frame.msgID == UBX.RaceBoxID.recordingStateChange,
                              let change = RecordingStateChange(payload: frame.payload) {
                        Text("Enregistrement \(change.label)").font(.caption)
                    }
                } else {
                    Text("Sélectionne une trame pour voir ses octets et sa valeur décodée.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(height: 130)
    }

    private static func value(_ x: Double?, _ format: String) -> String {
        x.map { String(format: format, $0) } ?? ""
    }

    private static func time(_ sample: RaceBoxSample?) -> String {
        sample?.date?.formatted(.iso8601.time(includingFractionalSeconds: true).timeSeparator(.colon)) ?? ""
    }

    private static func description(of s: RaceBoxSample) -> String {
        func f(_ x: Double, _ format: String) -> String { String(format: format, x) }
        let fix = "fix \(s.fixStatus) (flags " + String(format: "%02X", s.fixFlags) + ") · \(s.satellites) sat · pdop " + f(s.pdop, "%.2f")
        let pos = "lat " + f(s.latitude, "%.7f") + " · lon " + f(s.longitude, "%.7f")
            + " · alt WGS " + f(s.altitudeWGS, "%.1f") + " m · MSL " + f(s.altitudeMSL, "%.1f") + " m"
        let acc = "précision h " + f(s.horizontalAccuracy, "%.1f") + " m · v " + f(s.verticalAccuracy, "%.1f") + " m"
        let motion = "vitesse " + f(s.speed, "%.2f") + " m/s (" + f(s.speed * 3.6, "%.1f") + " km/h) ± " + f(s.speedAccuracy, "%.2f")
            + " · cap " + f(s.heading, "%.2f") + "° ± " + f(s.headingAccuracy, "%.2f")
        let g = "g x " + f(s.gForceX, "%.3f") + " · y " + f(s.gForceY, "%.3f") + " · z " + f(s.gForceZ, "%.3f")
        let gyro = "gyro x " + f(s.rotationX, "%.2f") + " · y " + f(s.rotationY, "%.2f") + " · z " + f(s.rotationZ, "%.2f") + " °/s"
        return [fix, pos, acc, motion, g, gyro].joined(separator: "\n")
    }
}
