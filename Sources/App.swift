import SwiftUI
import PhotosUI
import AVKit
import Vision

@main struct MangaHorrorApp: App {
    var body: some Scene { WindowGroup { StudioView().preferredColorScheme(.dark) } }
}
@MainActor struct StudioView: View {
    @State private var link = "https://mangatime.org/manhwa/copycat/chapter/1"
    @State private var selected: [PhotosPickerItem] = []
    @State private var pages: [UIImage] = []
    @State private var lines = ""
    @State private var status = "اختر رابط الفصل أو صوراً من جهازك"
    @State private var busy = false
    @State private var horror = true
    @State private var speech = true
    @State private var seconds = 5.0
    @State private var movie: URL?
    @State private var player: AVPlayer?
    @State private var preview = false
    @State private var index = 0
    @State private var narrator = AVSpeechSynthesizer()
    @State private var voiceID = ""
    private let red = Color(red: 0.9, green: 0.17, blue: 0.24)
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "eye.fill").font(.system(size: 45)).foregroundStyle(red)
                        Text("MANGA HORROR").font(.system(size: 33, weight: .black, design: .rounded))
                        Text("استوديو المانهوا السينمائي • نسخة تجريبية").foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(20).background(Color(red: 0.12, green: 0.08, blue: 0.10), in: RoundedRectangle(cornerRadius: 20))
                    Text("مصدر الفصل").font(.headline)
                    TextField("https://…", text: $link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).environment(\.layoutDirection, .leftToRight)
                    HStack {
                        Button { loadLink() } label: { Label("جلب الفصل", systemImage: "arrow.down.circle") }.buttonStyle(.borderedProminent).tint(red)
                        PhotosPicker(selection: $selected, maxSelectionCount: 60, selectionBehavior: .ordered, matching: .images) { Label("اختيار الصور", systemImage: "photo.on.rectangle") }.buttonStyle(.bordered)
                    }.disabled(busy)
                    if !pages.isEmpty {
                        Text("\(pages.count) صفحة / لقطة").font(.subheadline)
                        ScrollView(.horizontal) { HStack { ForEach(pages.indices, id: \.self) { i in Image(uiImage: pages[i]).resizable().scaledToFit().frame(width: 76, height: 116).clipShape(RoundedRectangle(cornerRadius: 7)) } } }
                    }
                    Toggle("مؤثرات الرعب والنبض", isOn: $horror).tint(red)
                    Toggle("قراءة الحوارات بالعربية", isOn: $speech).tint(red)
                    if speech {
                        Picker("الصوت", selection: $voiceID) { Text("الصوت العربي الافتراضي").tag(""); ForEach(AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("ar") }, id: \.identifier) { v in Text(v.name).tag(v.identifier) } }
                        Button("استخراج النص من الصور (OCR)") { recognize() }.disabled(pages.isEmpty || busy)
                        TextEditor(text: $lines).frame(minHeight: 100).scrollContentBackground(.hidden).padding(8).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                        Text("سطر لكل لقطة. راجع النص قبل القراءة. يعتمد OCR على اللغات المدعومة في الجهاز.").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("مدة اللقطة: \(Int(seconds)) ثوانٍ")
                    Slider(value: $seconds, in: 3...15, step: 1).tint(red)
                    Button { index = 0; preview = true } label: { Label("مشاهدة سينمائية", systemImage: "play.circle.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(red).disabled(pages.isEmpty || busy)
                    Button { export() } label: { Label("تصدير MP4", systemImage: "film").frame(maxWidth: .infinity) }.buttonStyle(.bordered).disabled(pages.isEmpty || busy)
                    if let movie { ShareLink(item: movie) { Label("حفظ / مشاركة الفيديو", systemImage: "square.and.arrow.up") }; if let player { VideoPlayer(player: player).frame(height: 330) } }
                    if busy { ProgressView().tint(red) }
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }.padding(20).disabled(preview)
            }.navigationBarTitleDisplayMode(.inline)
            .environment(\.layoutDirection, .rightToLeft)
            .onChange(of: selected) { _, items in importPhotos(items) }
            .fullScreenCover(isPresented: $preview, onDismiss: { narrator.stopSpeaking(at: .immediate) }) {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    if pages.indices.contains(index) { HorrorShot(image: pages[index], duration: seconds, horror: horror).id(index) }
                    Button { preview = false } label: { Image(systemName: "xmark.circle.fill").font(.largeTitle).padding(20) }
                }.task { await playPages() }
            }
        }
    }
    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }; busy = true; movie = nil; player = nil
        Task { var loaded: [UIImage] = []; for item in items { if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { loaded += split(image) } }; pages = loaded; status = "تم استيراد \(loaded.count) لقطة"; busy = false }
    }
    private func loadLink() {
        guard let url = URL(string: link), url.scheme == "https", url.host != nil else { status = "أدخل رابط HTTPS صالحاً"; return }
        busy = true; movie = nil; player = nil; status = "جارٍ جلب الصور…"
        Task { do { pages = try await ChapterLoader.load(url) { status = "تم جلب \($0) صفحة" }; status = "تم تجهيز \(pages.count) لقطة" } catch { status = "تعذر الجلب: \(error.localizedDescription). اختر الصور يدوياً." }; busy = false }
    }
    private func recognize() {
        busy = true; let input = pages
        Task { do { lines = try await Task.detached { try input.map { try recognizeArabic($0).replacingOccurrences(of: "\n", with: " ") } }.value.joined(separator: "\n"); status = "راجع النص المستخرج" } catch { status = error.localizedDescription }; busy = false }
    }
    private func textAt(_ i: Int) -> String { let a = lines.components(separatedBy: "\n"); return a.indices.contains(i) ? a[i] : "" }
    private func playPages() async {
        let ambience = HorrorAudio.previewPlayer(); if horror { ambience?.play() }; defer { ambience?.stop(); narrator.stopSpeaking(at: .immediate) }
        for i in pages.indices {
            if Task.isCancelled || !preview { return }; index = i
            if speech && !textAt(i).isEmpty { let u = AVSpeechUtterance(string: textAt(i)); u.voice = AVSpeechSynthesisVoice(identifier: voiceID) ?? AVSpeechSynthesisVoice(language: "ar-SA"); u.rate = 0.42; u.pitchMultiplier = 0.86; narrator.speak(u) }
            do { try await Task.sleep(for: .seconds(seconds)); while narrator.isSpeaking { try await Task.sleep(for: .milliseconds(150)) } } catch { return }
        }; preview = false
    }
    private func export() {
        let input = pages, script = lines.components(separatedBy: "\n"), duration = seconds, effects = horror, speak = speech, voice = voiceID
        busy = true; movie = nil; player = nil; status = "جارٍ إنشاء الفيديو…"
        Task { do { let url = try await MovieMaker.make(images: input, texts: speak ? script : [], seconds: duration, horror: effects, voice: voice) { status = $0 }; movie = url; player = AVPlayer(url: url); status = "تم إنشاء الفيديو" } catch { status = "خطأ: \(error.localizedDescription)" }; busy = false }
    }
}
struct HorrorShot: View {
    let image: UIImage; let duration: Double; let horror: Bool
    @State private var zoom = false
    var body: some View { GeometryReader { g in ZStack { Color.black; Image(uiImage: image).resizable().scaledToFit().frame(width: g.size.width, height: g.size.height).scaleEffect(zoom ? 1.09 : 1).contrast(horror ? 1.08 : 1).saturation(horror ? 0.82 : 1); if horror { RadialGradient(colors: [.clear, .black.opacity(0.62)], center: .center, startRadius: 70, endRadius: g.size.height * 0.67).allowsHitTesting(false) } }.clipped() }.onAppear { withAnimation(.easeInOut(duration: duration)) { zoom = true } } }
}
