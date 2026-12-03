//
//  SettingsView.swift
//  Pestaña Ajustes.
//

import SwiftUI
import AVFoundation

struct SettingsView: View {
    @EnvironmentObject var glasses: GlassesModel
    @EnvironmentObject var gallery: GalleryStore
    @EnvironmentObject var expiry: ExpiryReminder

    @State private var showKey = false
    @State private var showScan = false
    @State private var showTools = false
    @State private var confirmUnbind = false
    @State private var confirmGallery = false
    @State private var confirmHistory = false
    @State private var model = ClaudeBridge.model()
    @State private var followUp = ClaudeBridge.continueListening()
    @State private var streaming = ClaudeBridge.streamingEnabled()
    @State private var beepCue = ClaudeBridge.beepCue()
    @State private var serverASR = ClaudeBridge.serverRecognition()
    @State private var modernASR = ClaudeBridge.modernRecognition()
    @State private var pauseLevel = ClaudeBridge.pauseLevel()
    @State private var sayReminders = ReminderAnnouncer.enabled
    @State private var modernStatus = ""
    @State private var liveActivity = LiveActivityController.enabled
    @State private var urgentReminders = ClaudeTools.urgentReminders
    @State private var wakeWord = false
    @State private var wakeWordKnown = false
    @State private var wakeWordBusy = false
    @State private var hasKey = ClaudeBridge.apiKey() != nil

    private let models: [(String, String, String)] = [
        ("claude-sonnet-5-5", "Sonnet 5.5", "Equilibrio entre rapidez y calidad"),
        ("claude-haiku-5-5", "Haiku 5.5", "El más rápido y económico"),
        ("claude-opus-5-5", "Opus 5.5", "Más capaz con fotos y razonamiento"),
        ("claude-fable-5-2", "Fable 5.2", "El más capaz, más caro"),
    ]

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "eyeglasses").font(.system(size: 30, weight: .light))
                            .frame(width: 56, height: 56).background(Theme.cardHigh).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(glasses.name).font(.system(size: 18, weight: .semibold))
                            Text(glasses.statusText).font(.system(size: 14)).foregroundColor(Theme.textSecondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section(header: Text("Asistente"), footer: Text("La clave se guarda cifrada en el llavero de este iPhone.")) {
                    Button { showKey = true } label: {
                        row("key.fill", "Clave de API", detail: hasKey ? "Guardada" : "Falta", detailColor: hasKey ? Theme.textSecondary : .orange)
                    }
                    NavigationLink(destination:
                        List {
                            ForEach(models.indices, id: \.self) { i in
                                let m = models[i]
                                Button {
                                    ClaudeBridge.setModel(m.0)
                                    model = m.0
                                    UISelectionFeedbackGenerator().selectionChanged()
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(m.1).foregroundColor(.white)
                                            Text(m.2).font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                                        }
                                        Spacer()
                                        if model == m.0 { Image(systemName: "checkmark").foregroundColor(Theme.accent) }
                                    }
                                }
                            }
                        }
                        .navigationTitle("Modelo")
                    ) {
                        row("cpu", "Modelo", detail: models.first { $0.0 == model }?.1 ?? model)
                    }
                    Toggle(isOn: $followUp) { rowLabel("ear.fill", "Seguir escuchando al responder") }
                        .tint(Theme.accent)
                        .onChange(of: followUp) { ClaudeBridge.setContinueListening($0) }
                    Toggle(isOn: $streaming) { rowLabel("text.bubble.fill", "Hablar mientras escribe") }
                        .tint(Theme.accent)
                        .onChange(of: streaming) { ClaudeBridge.setStreamingEnabled($0) }
                    Toggle(isOn: $beepCue) { rowLabel("bell.fill", "Bip para hablar (en vez de \"Te escucho\")") }
                        .tint(Theme.accent)
                        .onChange(of: beepCue) { ClaudeBridge.setBeepCue($0) }
                    VStack(alignment: .leading, spacing: 8) {
                        rowLabel("timer", "Espera antes de responder")
                        Picker("Espera antes de responder", selection: $pauseLevel) {
                            Text("Corta").tag(0)
                            Text("Normal").tag(1)
                            Text("Larga").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: pauseLevel) { ClaudeBridge.setPauseLevel($0) }
                        Text("Cuánto silencio espera la IA para saber que terminaste de hablar. Si te corta, usa Larga.")
                            .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                    }
                    Toggle(isOn: $serverASR) { rowLabel("waveform", "Entender la voz en línea (más preciso)") }
                        .tint(Theme.accent)
                        .onChange(of: serverASR) { ClaudeBridge.setServerRecognition($0) }
                    if ClaudeBridge.shared().modernSpeech?.engineAvailable == true {
                        // Reconocimiento nuevo de Apple (iOS 26), en el iPhone. Para comparar con el de siempre.
                        Toggle(isOn: $modernASR) { rowLabel("cpu", "Motor de voz nuevo de Apple (iOS 26)") }
                            .tint(Theme.accent)
                            .onChange(of: modernASR) { on in
                                ClaudeBridge.setModernRecognition(on)
                                if on {
                                    modernStatus = "Preparando el español…"
                                    ClaudeBridge.shared().modernSpeech?.prepare { modernStatus = $0 }
                                } else {
                                    modernStatus = ""
                                }
                            }
                        if !modernStatus.isEmpty {
                            Text(modernStatus).font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                        }
                    }
                    if LiveActivityController.supported {
                        Toggle(isOn: $liveActivity) { rowLabel("lock.iphone", "Estado en la pantalla bloqueada") }
                            .tint(Theme.accent)
                            .onChange(of: liveActivity) { LiveActivityController.enabled = $0 }
                    }
                    Toggle(isOn: $sayReminders) { rowLabel("speaker.wave.2.fill", "Decir los recordatorios por los lentes") }
                        .tint(Theme.accent)
                        .onChange(of: sayReminders) { ReminderAnnouncer.enabled = $0 }
                    Toggle(isOn: $urgentReminders) { rowLabel("bell.badge.fill", "Recordatorios urgentes (traspasan No molestar)") }
                        .tint(Theme.accent)
                        .onChange(of: urgentReminders) { ClaudeTools.urgentReminders = $0 }
                    NavigationLink(destination: MemoryView()) {
                        row("brain.head.profile", "Memoria", detail: "\(ClaudeMemory.shared().items.count)")
                    }
                    NavigationLink(destination: VoiceCorrectionsView()) {
                        row("character.cursor.ibeam", "Correcciones de voz", detail: "\(VoiceCorrections.shared().items.count)")
                    }
                }

                Section(header: Text("Voz")) {
                    NavigationLink(destination: VoicePickerView()) {
                        row("waveform", "Voz del asistente", detail: ClaudeBridge.currentVoiceName())
                    }
                    NavigationLink(destination: AudioSettingsView()) {
                        row("speaker.wave.3.fill", "Sonido en los lentes", detail: LensSpeechPlayer.enhancedVoice ? "Optimizado" : "Normal")
                    }
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: { row("arrow.down.circle", "Descargar voces más naturales") }
                }

                Section(header: Text("Lentes")) {
                    Button { showScan = true } label: {
                        row("antenna.radiowaves.left.and.right", glasses.connected ? "Vincular otros lentes" : "Buscar y vincular lentes")
                    }
                    NavigationLink(destination: PhotoQualityView()) {
                        row("camera.aperture", "Calidad de la foto de IA", detail: PhotoQualityView.name(GlassesHub.aiPhotoQuality))
                    }
                    NavigationLink(destination: EventLogView()) { row("list.bullet.rectangle", "Eventos de los lentes", detail: "\(glasses.eventLog.count)") }
                    Toggle(isOn: Binding(get: { wakeWord }, set: { on in
                        wakeWordBusy = true
                        glasses.hub.setVoiceWakeup(on: on) { ok in
                            wakeWordBusy = false
                            if ok { wakeWord = on }
                        }
                    })) {
                        rowLabel("waveform.and.mic", wakeWordKnown ? "Activar con \"Hey Cyan\"" : "Activar con \"Hey Cyan\" (conecta los lentes)")
                    }
                    .tint(Theme.accent)
                    .disabled(!glasses.connected || !wakeWordKnown || wakeWordBusy)
                    .onAppear { loadWakeWord() }
                    .onChange(of: glasses.state) { _ in loadWakeWord() }
                    NavigationLink(destination: GlassesFeaturesView()) { row("sparkles", "Probar funciones de los lentes") }
                    NavigationLink(destination: AudioProbeView()) { row("waveform.badge.magnifyingglass", "Prueba: ¿la voz llega como datos?") }
                    Button { showTools = true } label: { row("wrench.and.screwdriver", "Herramientas avanzadas") }
                    Button(role: .destructive) { confirmUnbind = true } label: { rowLabel("xmark.circle", "Desvincular lentes", tint: .red) }
                }

                Section(header: Text("Galería")) {
                    Toggle(isOn: $gallery.autoSaveToPhotos) { rowLabel("photo.on.rectangle", "Guardar importaciones en Fotos") }
                        .tint(Theme.accent)
                    Button(role: .destructive) { confirmGallery = true } label: { rowLabel("trash", "Borrar galería de la app", tint: .red) }
                    Button(role: .destructive) { confirmHistory = true } label: { rowLabel("bubble.left.and.bubble.right", "Borrar historial de la IA", tint: .red) }
                }

                Section(header: Text("Instalación"),
                        footer: Text("Con la cuenta gratuita de Apple la app funciona 7 días. Antes de que venza, reinstala el último .ipa con Sideloadly: tus datos se conservan.")) {
                    row("number", "Versión de la app", detail: "\(BuildInfo.commit) · \(BuildInfo.date)")
                    row("calendar.badge.clock", "Vence", detail: expiry.expirationText)
                    row("hourglass", "Tiempo restante", detail: expiry.remainingText, detailColor: expiry.shouldWarn ? .orange : Theme.textSecondary)
                    Toggle(isOn: $expiry.notificationsEnabled) { rowLabel("bell.badge", "Avisarme antes de que venza") }
                        .tint(Theme.accent)
                        .onChange(of: expiry.notificationsEnabled) { _ in expiry.scheduleNotifications() }
                }

                Section {
                    row("info.circle", "Versión", detail: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "—")
                }
            }
            .listStyle(.insetGrouped)
            .lentesListBackground()
            .navigationTitle("Ajustes")
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 80) }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showKey, onDismiss: { hasKey = ClaudeBridge.apiKey() != nil }) { ApiKeySheet() }
        .sheet(isPresented: $showScan, onDismiss: { glasses.claim() }) { ScanScreen().ignoresSafeArea() }
        .sheet(isPresented: $showTools, onDismiss: { glasses.claim() }) { AdvancedToolsScreen().ignoresSafeArea() }
        .onChange(of: glasses.state) { s in if s == .connected && showScan { showScan = false } }
        .confirmationDialog("¿Desvincular los lentes?", isPresented: $confirmUnbind, titleVisibility: .visible) {
            Button("Desvincular", role: .destructive) { glasses.hub.unbind() }
        }
        .confirmationDialog("¿Borrar todas las fotos y videos de la app?", isPresented: $confirmGallery, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) { gallery.deleteAll() }
        } message: { Text("No se borran de los lentes ni de la app Fotos.") }
        .confirmationDialog("¿Borrar el historial de la IA?", isPresented: $confirmHistory, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) {
                ClaudeBridge.shared().clearEntries()
                ClaudeBridge.shared().resetConversation()
            }
        }
    }

    private func rowLabel(_ icon: String, _ title: String, tint: Color = .white) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 24).foregroundColor(tint == .white ? Theme.accent : tint)
            Text(title).foregroundColor(tint)
        }
    }

    private func row(_ icon: String, _ title: String, detail: String? = nil, detailColor: Color = Theme.textSecondary) -> some View {
        HStack {
            rowLabel(icon, title)
            Spacer()
            if let detail = detail { Text(detail).foregroundColor(detailColor).lineLimit(1) }
        }
    }
}

// MARK: - Clave de API

extension SettingsView {
    /// Lee de los lentes si "Hey Cyan" está activo (lo guardan ellos, no la app).
    func loadWakeWord() {
        guard glasses.connected else { wakeWordKnown = false; return }
        glasses.hub.fetchVoiceWakeup { state in
            wakeWordKnown = state >= 0
            wakeWord = state == 1
        }
    }
}

struct ApiKeySheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @State private var key = ""

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Pega tu clave de console.anthropic.com. Empieza con sk-ant-.")
                    .foregroundColor(Theme.textSecondary)
                SecureField(ClaudeBridge.apiKey() == nil ? "sk-ant-…" : "Clave guardada (vacío = mantener)", text: $key)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .padding(14).background(Theme.cardHigh).clipShape(RoundedRectangle(cornerRadius: 14))
                Button("Guardar") {
                    if !key.trimmingCharacters(in: .whitespaces).isEmpty { ClaudeBridge.setApiKey(key) }
                    presentationMode.wrappedValue.dismiss()
                }
                .buttonStyle(PillButtonStyle())
                Spacer()
            }
            .padding(20)
            .background(AmbientBackground())
            .navigationTitle("Clave de API")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { presentationMode.wrappedValue.dismiss() } } }
        }
        .lentesSheet()
    }
}

// MARK: - Voces

struct VoicePickerView: View {
    @State private var selected = ClaudeBridge.voiceIdentifier()
    private let voices = ClaudeBridge.spanishVoices()

    var body: some View {
        List {
            Section(footer: Text("Las voces \"premium\" y \"mejoradas\" suenan mucho más naturales. Se descargan en Ajustes del iPhone → Accesibilidad → Contenido leído → Voces → Español.")) {
                voiceRow(id: nil, title: "Automática", subtitle: "La mejor voz femenina instalada (prioriza Chile)")
                ForEach(voices, id: \.identifier) { v in
                    voiceRow(id: v.identifier, title: v.name, subtitle: subtitle(v))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Voz")
    }

    private func subtitle(_ v: AVSpeechSynthesisVoice) -> String {
        // Valores crudos: 3 = premium (iOS 16+), 2 = mejorada.
        let quality = v.quality.rawValue >= 3 ? "Premium" : (v.quality.rawValue == 2 ? "Mejorada" : "Básica")
        let gender: String
        switch v.gender {
        case .female: gender = "Femenina"
        case .male: gender = "Masculina"
        default: gender = ""
        }
        return [v.language, gender, quality].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func voiceRow(id: String?, title: String, subtitle: String) -> some View {
        Button {
            ClaudeBridge.setVoiceIdentifier(id)
            selected = id
            ClaudeBridge.shared().previewVoice()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundColor(.white)
                    Text(subtitle).font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                }
                Spacer()
                if selected == id { Image(systemName: "checkmark").foregroundColor(Theme.accent) }
            }
        }
    }
}

// MARK: - Sonido

struct AudioSettingsView: View {
    @State private var enhanced = LensSpeechPlayer.enhancedVoice
    @State private var rate = Double(LensSpeechPlayer.speechRateFactor)
    @State private var volume = Double(LensSpeechPlayer.extraVolumeDB)
    @State private var clarity = Double(LensSpeechPlayer.clarityDB)
    @State private var micSource = ClaudeBridge.micSource().rawValue

    var body: some View {
        List {
            Section(footer: Text("Pasa la voz por un ecualizador, un compresor y un limitador pensados para los parlantes pequeños de los lentes: quita graves que no pueden reproducir, realza la voz y sube el volumen sin saturar.")) {
                Toggle(isOn: $enhanced) { Label("Voz optimizada para lentes", systemImage: "waveform.badge.plus") }
                    .tint(Theme.accent)
                    .onChange(of: enhanced) { LensSpeechPlayer.enhancedVoice = $0 }
            }

            Section(header: Text("Ajuste fino"), footer: Text("Toca \"Probar\" después de mover un control para escuchar cómo queda.")) {
                sliderRow("Volumen extra", value: $volume, range: 0...10, step: 1, text: "+\(Int(volume)) dB")
                .disabled(!enhanced)
                sliderRow("Claridad", value: $clarity, range: 0...9, step: 1, text: "+\(Int(clarity)) dB")
                .disabled(!enhanced)
                sliderRow("Velocidad", value: $rate, range: 0.8...1.3, step: 0.05, text: String(format: "%.2fx", rate))
                Button {
                    ClaudeBridge.shared().previewVoice()
                } label: { Label("Probar", systemImage: "play.circle.fill") }
            }

            Section(header: Text("Micrófono para preguntar"),
                    footer: Text("Lentes por datos (nuevo): los lentes mandan tu voz como datos, como la app HeyCyan. No usa el micrófono del iPhone ni el modo llamada, así que funciona con la app cerrada y el sonido queda siempre en calidad de música. Si falla, usa el micrófono de siempre.\n\nBluetooth tiene dos modos: \"música\" (buena calidad, sin micrófono) y \"llamada\" (con micrófono, pero suena como teléfono antiguo). Con \"Lentes (modo llamada)\" los lentes cambian de modo en cada pregunta. Con el micrófono del iPhone la voz queda en calidad de música, pero el iPhone tiene que estar cerca de tu boca.")) {
                Picker(selection: $micSource) {
                    Text("Lentes por datos (nuevo)").tag(ClaudeMicSource.glassesData.rawValue)
                    Text("Lentes (modo llamada)").tag(ClaudeMicSource.glassesCall.rawValue)
                    Text("Micrófono del iPhone").tag(ClaudeMicSource.phone.rawValue)
                } label: { EmptyView() }
                .pickerStyle(.inline)
                .onChange(of: micSource) { ClaudeBridge.setMicSource(ClaudeMicSource(rawValue: $0) ?? .glassesCall) }
            }

            Section(header: Text("Consejos")) {
                Label("Sube el volumen con los botones del iPhone mientras habla la IA: el volumen de los lentes es aparte del de las llamadas.", systemImage: "speaker.plus")
                Label("Descarga una voz \"mejorada\" o \"premium\" (Francisca mejorada) en Ajustes → Accesibilidad → Contenido leído → Voces.", systemImage: "arrow.down.circle")
            }
            .font(.system(size: 14))
            .foregroundColor(Theme.textSecondary)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sonido en los lentes")
        .onChange(of: volume) { LensSpeechPlayer.extraVolumeDB = Float($0) }
        .onChange(of: clarity) { LensSpeechPlayer.clarityDB = Float($0) }
        .onChange(of: rate) { LensSpeechPlayer.speechRateFactor = Float($0) }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                           text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(text).foregroundColor(Theme.textSecondary).font(.system(size: 15, design: .rounded))
            }
            Slider(value: value, in: range, step: step)
            .tint(Theme.accent)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Registro de eventos

// MARK: - Memoria personal

struct VoiceCorrectionsView: View {
    @State private var items: [[AnyHashable: Any]] = []
    @State private var confirmClear = false

    var body: some View {
        List {
            Section(footer: Text("Cuando el asistente entiende mal una palabra, toca \"Corregir\" bajo la respuesta en el chat y escribe lo que dijiste. La app aprende el cambio y lo arregla sola las próximas veces. Para borrar una, desliza hacia la izquierda.")) {
                if items.isEmpty {
                    Text("Todavía no hay correcciones.").foregroundColor(Theme.textSecondary)
                }
                ForEach(items.indices, id: \.self) { i in
                    HStack(spacing: 8) {
                        Text(items[i]["de"] as? String ?? "").foregroundColor(Theme.textSecondary).strikethrough()
                        Image(systemName: "arrow.right").font(.system(size: 12)).foregroundColor(Theme.textSecondary)
                        Text(items[i]["a"] as? String ?? "")
                    }
                }
                .onDelete { offsets in
                    for i in offsets.sorted(by: >) { VoiceCorrections.shared().remove(at: UInt(i)) }
                    reload()
                }
            }
            if !items.isEmpty {
                Section {
                    Button(role: .destructive) { confirmClear = true } label: { Label("Borrar todas", systemImage: "trash") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Correcciones de voz")
        .onAppear(perform: reload)
        .alert("¿Borrar todas las correcciones?", isPresented: $confirmClear) {
            Button("Borrar", role: .destructive) { VoiceCorrections.shared().removeAll(); reload() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func reload() { items = VoiceCorrections.shared().items }
}

struct MemoryView: View {
    @State private var items: [[AnyHashable: Any]] = []
    @State private var confirmClear = false
    @State private var transferMessage = ""

    var body: some View {
        List {
            Section(footer: Text("Dile a los lentes \"recuerda que…\" y la IA lo guarda aquí, solo en este iPhone. Pregúntale después, por ejemplo \"¿dónde estacioné?\". Para borrar, desliza hacia la izquierda o dile \"olvida…\".")) {
                if items.isEmpty {
                    Text("Todavía no hay nada guardado.").foregroundColor(Theme.textSecondary)
                }
                ForEach(items.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(items[i]["texto"] as? String ?? "")
                        if let date = items[i]["fecha"] as? Date {
                            Text(ClaudeMemory.shared().spokenDate(date)).font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onDelete { offsets in
                    for i in offsets {
                        if let id = items[i]["id"] as? String { _ = ClaudeMemory.shared().removeId(id) }
                    }
                    reload()
                }
            }
            Section(header: Text("Pasar la memoria a otra instalación"),
                    footer: Text(transferMessage.isEmpty ? "Copia la memoria aquí y pégala en la otra app (por ejemplo, al pasar a la versión de TestFlight)." : transferMessage)) {
                Button {
                    UIPasteboard.general.string = ClaudeMemory.shared().exportText()
                    transferMessage = "Memoria copiada (\(items.count) recuerdos). Ábrela en la otra app y toca \"Pegar memoria\"."
                } label: { Label("Copiar memoria", systemImage: "doc.on.doc") }
                .disabled(items.isEmpty)
                Button {
                    let added = ClaudeMemory.shared().importText(UIPasteboard.general.string ?? "")
                    transferMessage = added < 0 ? "Lo copiado no es una memoria de esta app." : "Se agregaron \(added) recuerdos."
                    reload()
                } label: { Label("Pegar memoria", systemImage: "doc.on.clipboard") }
            }
            if !items.isEmpty {
                Section {
                    Button(role: .destructive) { confirmClear = true } label: { Label("Borrar toda la memoria", systemImage: "trash") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Memoria")
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.ClaudeMemoryChanged)) { _ in reload() }
        .alert("¿Borrar toda la memoria?", isPresented: $confirmClear) {
            Button("Borrar todo", role: .destructive) { ClaudeMemory.shared().removeAll(); reload() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func reload() { items = ClaudeMemory.shared().items }
}

// MARK: - Calidad de la foto de IA

struct PhotoQualityView: View {
    @State private var quality = GlassesHub.aiPhotoQuality
    @State private var testResult = ""

    static let levels: [(Int, String, String)] = [
        (-1, "Como antes", "La que entrega el SDK (512×384)."),
        (0, "Instantánea", "La más rápida y liviana."),
        (1, "Rápida", ""),
        (2, "Fluida", ""),
        (3, "Fina (recomendada)", "Buen equilibrio entre nitidez y rapidez."),
        (4, "Más clara", "640×480; tarda unos 12 s en llegar."),
    ]

    static func name(_ value: Int) -> String { levels.first { $0.0 == value }?.1 ?? "Como antes" }

    var body: some View {
        List {
            Section(footer: Text("Son los niveles de \"claridad\" de la app oficial para Bluetooth. Se aplica a las fotos que pide la app. \"Detallada\" ya no está: es para Wi-Fi y por Bluetooth tardaba 15 a 20 s. Para leer letra chica o ver mucho detalle usa la Foto HD.")) {
                ForEach(Self.levels.indices, id: \.self) { index in
                    let level = Self.levels[index]
                    Button {
                        quality = level.0
                        GlassesHub.aiPhotoQuality = level.0
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(level.1).foregroundColor(.white)
                                if !level.2.isEmpty {
                                    Text(level.2).font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                                }
                            }
                            Spacer()
                            if quality == level.0 { Image(systemName: "checkmark").foregroundColor(Theme.accent) }
                        }
                    }
                }
            }
            Section(footer: Text("Si la foto de la doble pulsación tarda mucho en llegar (más de 10 s), toca aquí: los lentes sacan una foto de ajuste con la calidad elegida arriba (no se le pregunta a la IA) y recuerdan esa calidad. Después prueba la doble pulsación.")) {
                Button("Restablecer fotos rápidas") {
                    testResult = GlassesHub.shared().restoreFastPhotos()
                        ? "Foto de ajuste pedida. Espera unos segundos y haz la doble pulsación."
                        : "No se pudo: revisa que los lentes estén conectados."
                }
                if !testResult.isEmpty {
                    Text(testResult).font(.system(size: 14)).foregroundColor(Theme.textSecondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Foto de IA")
    }
}

// MARK: - Probar funciones de los lentes

struct GlassesFeaturesView: View {
    @State private var results: [String: String] = [:]
    @State private var running: String?

    private let groups: [(String, String, [(String, String)])] = [
        ("Encontrar los lentes", "Si los lentes están cerca, deberían sonar.", [("sonar", "Hacer sonar los lentes")]),
        ("Palabra de activación", "Los lentes escuchan una palabra clave y se activan sin apretar el botón. Actívala y prueba decir \"Hey Cyan\" u otras palabras; mira si aparece \"BOTÓN DE VOZ\" en Eventos de los lentes.",
         [("activacion_estado", "Ver si está activa"), ("activacion_on", "Activar"), ("activacion_off", "Desactivar")]),
        ("Detección de uso", "Si los lentes saben cuándo los tienes puestos. Pruébalo con los lentes puestos y sacados.",
         [("uso_estado", "Ver estado"), ("uso_on", "Activar"), ("uso_off", "Desactivar")]),
        ("Volumen de los lentes", "El volumen propio de los lentes (aparte del iPhone).",
         [("volumen", "Ver volumen"), ("volumen_subir", "Subir uno"), ("volumen_bajar", "Bajar uno")]),
        ("Aviso de IA en los lentes", "Le dice a los lentes que la IA está pensando o hablando. Fíjate si suenan, vibran o cambia la luz.",
         [("ia_pensando", "IA pensando"), ("ia_hablando", "IA hablando"), ("ia_detener", "Terminar")]),
        ("Información", "", [("version", "Versión de los lentes"), ("config", "Configuración")]),
    ]

    var body: some View {
        List {
            Section(footer: Text("Prueba cada función con los lentes puestos y cuéntale a Claude qué pasó. Los resultados también quedan en Eventos de los lentes.")) {
                EmptyView()
            }
            ForEach(groups.indices, id: \.self) { g in
                let group = groups[g]
                Section(header: Text(group.0), footer: group.1.isEmpty ? nil : Text(group.1)) {
                    ForEach(group.2.indices, id: \.self) { i in
                        let item = group.2[i]
                        Button {
                            running = item.0
                            GlassesHub.shared().runFeatureTest(item.0) { text in
                                results[item.0] = text
                                if running == item.0 { running = nil }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.1)
                                    Spacer()
                                    if running == item.0 { ProgressView() }
                                }
                                if let r = results[item.0] {
                                    Text(r).font(.system(size: 12)).foregroundColor(Theme.textSecondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Funciones de los lentes")
    }
}

// MARK: - Prueba de audio por datos

struct AudioProbeView: View {
    @State private var running = false
    @State private var step = ""
    @State private var secondsLeft = 0
    @State private var report = ""
    @State private var hasCapture = false

    var body: some View {
        List {
            Section(footer: Text("Revisa si los lentes pueden mandar tu voz como datos, igual que lo hace la app HeyCyan. Si es así, el asistente podría funcionar con la app cerrada y sin pasar los lentes a modo llamada. Dura unos 30 segundos. Ten los lentes puestos y conectados.")) {
                if running {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(step).font(.system(size: 20, weight: .semibold))
                        Text("\(secondsLeft) s").font(.system(size: 40, weight: .bold, design: .rounded)).foregroundColor(Theme.accent)
                    }
                    .padding(.vertical, 8)
                    Button(role: .destructive) { AudioProbe.shared().cancel() } label: { Label("Cancelar", systemImage: "xmark.circle") }
                } else {
                    Button {
                        report = ""
                        running = true
                        AudioProbe.shared().start(progress: { s, left in
                            step = s
                            secondsLeft = left
                        }, completion: { text in
                            report = text
                            running = false
                            hasCapture = AudioProbe.shared().hasCapture
                        })
                    } label: { Label("Empezar la prueba", systemImage: "play.circle.fill") }
                }
            }
            if !report.isEmpty {
                if hasCapture {
                    Section(footer: Text("Es lo que llegó de los lentes en el paso 2, decodificado. Si oyes tu voz contando, los lentes pueden mandar la voz como datos.")) {
                        Button { AudioProbe.shared().playLastCapture() } label: { Label("Escuchar lo grabado", systemImage: "play.circle.fill") }
                    }
                }
                Section(header: Text("Informe (también queda en Eventos de los lentes)")) {
                    Button { UIPasteboard.general.string = report } label: { Label("Copiar el informe", systemImage: "doc.on.doc") }
                    Text(report).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                }
            }
            Section(header: Text("Otra pista")) {
                Text("En el iPhone, abre Ajustes → General → Información y baja hasta el final. Si aparecen los lentes como accesorio, usan el canal iAP2 (el mismo tipo de canal que usan los lentes de Meta). Sácale una captura.")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textSecondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Prueba de audio")
        .onDisappear { if running { AudioProbe.shared().cancel() } }
    }
}

struct EventLogView: View {
    @EnvironmentObject var glasses: GlassesModel
    var body: some View {
        List {
            Section(header: Text("Usa los botones de los lentes y mira qué llega")) {
                if glasses.eventLog.isEmpty {
                    Text("Todavía no llegan señales.").foregroundColor(Theme.textSecondary)
                }
                ForEach(Array(glasses.eventLog.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 12, design: .monospaced))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Eventos")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("Copiar") { UIPasteboard.general.string = glasses.eventLog.joined(separator: "\n") }
                Button("Borrar") { glasses.hub.clearEventLog() }
            }
        }
    }
}
