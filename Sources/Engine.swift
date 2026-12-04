import Foundation
import UIKit
import AVFoundation
import Vision
import CoreVideo

struct StudioError: LocalizedError { let message: String; var errorDescription: String? { message } }

func split(_ image: UIImage) -> [UIImage] {
    guard let cg = image.cgImage else { return [image] }
    let w = cg.width, h = cg.height, height = Int(Double(w) * 1.9)
    guard height > 0, h > Int(Double(height) * 1.15) else { return [image] }
    let step = max(1, Int(Double(height) * 0.87)); var starts = Array(stride(from: 0, through: h - height, by: step)); if starts.last != h-height { starts.append(h-height) }
    return starts.compactMap { y in cg.cropping(to: CGRect(x: 0, y: y, width: w, height: height)).map { UIImage(cgImage: $0) } }
}
func recognizeArabic(_ image: UIImage) throws -> String {
    guard let cg = image.cgImage else { return "" }
    let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate
    let languages = try req.supportedRecognitionLanguages(); guard let arabic = languages.first(where: { $0.hasPrefix("ar") }) else { throw StudioError(message: "التعرف العربي غير مدعوم على إصدار النظام الحالي؛ اكتب النص يدوياً.") }
    req.recognitionLanguages = [arabic]; req.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
    return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}
enum ChapterLoader {
    @MainActor static func load(_ url: URL, progress: (Int) -> Void) async throws -> [UIImage] {
        var req = URLRequest(url: url, timeoutInterval: 25); req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Version/17.0 Mobile Safari/604.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StudioError(message: "تعذر فتح الموقع") }
        let html = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "&amp;", with: "&")
        let regex = try NSRegularExpression(pattern: #"(?:https?://[^\s"'<>]+)?/uploads/chapter/[^\s"'<>\\?]+?\.(?:png|jpe?g|webp)(?:\?[^\s"'<>\\]*)?"#, options: .caseInsensitive)
        var urls: [URL] = []; var seen = Set<String>()
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) { if let range = Range(match.range, in: html), let u = URL(string: String(html[range]), relativeTo: url)?.absoluteURL, u.scheme == "https", seen.insert(u.path).inserted { urls.append(u) } }
        urls.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let sequential = urls.count == 1 && urls[0].path.contains("/w000.")
        if sequential { let base = urls[0].absoluteString; urls = (0..<100).compactMap { URL(string: base.replacingOccurrences(of: "/w000.", with: String(format: "/w%03d.", $0))) } }
        guard !urls.isEmpty else { throw StudioError(message: "لم يظهر رابط الصور في الصفحة") }
        var result: [UIImage] = []; var count = 0; var last: Data?
        for u in urls.prefix(100) {
            do { var request = URLRequest(url: u, timeoutInterval: 12); request.setValue(url.absoluteString, forHTTPHeaderField: "Referer"); let (bytes, res) = try await URLSession.shared.data(for: request); guard (res as? HTTPURLResponse)?.statusCode == 200, let im = UIImage(data: bytes), bytes != last else { if sequential { break }; continue }; last = bytes; result += split(im); count += 1; progress(count) } catch { if sequential { break } }
        }
        guard !result.isEmpty else { throw StudioError(message: "لم يتم تنزيل أي صورة") }; return result
    }
}
enum HorrorAudio {
    static func wav(seconds: Double) -> Data {
        let rate = 24000, n = max(1, Int(seconds * 24000)); var d = Data()
        func s(_ value: String) { d.append(contentsOf: value.utf8) }
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { d.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { d.append(contentsOf: $0) } }
        s("RIFF"); u32(UInt32(36+n*2)); s("WAVEfmt "); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate*2)); u16(2); u16(16); s("data"); u32(UInt32(n*2))
        for i in 0..<n { let t = Double(i)/Double(rate), b = t.truncatingRemainder(dividingBy: 1.45); let beat = exp(-pow((b-0.12)/0.055, 2)) + 0.55*exp(-pow((b-0.32)/0.07, 2)); let sample = 0.045*sin(2*Double.pi*43*t) + 0.018*sin(2*Double.pi*57*t) + 0.13*beat*sin(2*Double.pi*54*t); u16(UInt16(bitPattern: Int16(sample*32767))) }; return d
    }
    static func previewPlayer() -> AVAudioPlayer? { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default); try? AVAudioSession.sharedInstance().setActive(true); let p = try? AVAudioPlayer(data: wav(seconds: 14.5)); p?.numberOfLoops = -1; p?.volume = 0.5; return p }
}
@MainActor final class SpeechFile {
    private let synth = AVSpeechSynthesizer()
    func write(_ text: String, voice: String, to url: URL) async throws -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let utterance = AVSpeechUtterance(string: text); utterance.voice = AVSpeechSynthesisVoice(identifier: voice) ?? AVSpeechSynthesisVoice(language: "ar-SA"); utterance.rate = 0.42; utterance.pitchMultiplier = 0.86
        return try await withCheckedThrowingContinuation { continuation in
            var file: AVAudioFile?; var done = false; var wrote = false
            synth.write(utterance) { buffer in
                guard !done, let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 { done = true; file = nil; continuation.resume(returning: wrote); return }
                do { if file == nil { file = try AVAudioFile(forWriting: url, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved) }; try file?.write(from: pcm); wrote = true } catch { done = true; continuation.resume(throwing: error) }
            }
        }
    }
}
@MainActor enum MovieMaker {
    static func make(images: [UIImage], texts: [String], seconds: Double, horror: Bool, voice: String, progress: (String) -> Void) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let silent = dir.appendingPathComponent("silent.mp4"), output = dir.appendingPathComponent("MangaHorror.mp4")
        let speaker = SpeechFile(); var durations = [Double](), voices = [URL?]()
        for i in images.indices {
            var length = seconds; var audio: URL? = nil
            if texts.indices.contains(i), !texts[i].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                progress("تسجيل الصوت \(i+1)/\(images.count)"); let file = dir.appendingPathComponent("voice\(i).caf")
                if try await speaker.write(texts[i], voice: voice, to: file) { let duration = try await AVURLAsset(url: file).load(.duration); length = max(seconds, duration.seconds + 0.5); audio = file }
            }; durations.append(ceil(length*24)/24); voices.append(audio)
        }
        let w = 720, h = 1280, fps: Int32 = 24
        let writer = try AVAssetWriter(outputURL: silent, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h]); input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h, kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true]); guard writer.canAdd(input) else { throw StudioError(message: "تعذر إنشاء الفيديو") }; writer.add(input); guard writer.startWriting() else { throw writer.error ?? StudioError(message: "تعذر بدء التصدير") }; writer.startSession(atSourceTime: .zero)
        var frame: Int64 = 0
        for i in images.indices {
            progress("إنشاء اللقطة \(i+1)/\(images.count)"); let count = max(1, Int(round(durations[i]*Double(fps))))
            for j in 0..<count {
                while !input.isReadyForMoreMediaData { if writer.status != .writing { throw writer.error ?? StudioError(message: "فشل ترميز الفيديو") }; try await Task.sleep(for: .milliseconds(5)) }
                let t = Double(j)/Double(max(1,count-1)); let timestamp = CMTime(value: frame, timescale: fps)
                let ok = autoreleasepool { () -> Bool in
                    guard let pool = adaptor.pixelBufferPool else { return false }; var p: CVPixelBuffer?; guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &p) == kCVReturnSuccess, let p else { return false }
                    CVPixelBufferLockBaseAddress(p, []); defer { CVPixelBufferUnlockBaseAddress(p, []) }
                    guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(p), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(p), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue), let cg = images[i].cgImage else { return false }
                    ctx.setFillColor(UIColor.black.cgColor); ctx.fill(CGRect(x:0,y:0,width:w,height:h)); let scale = min(Double(w)/Double(cg.width),Double(h)/Double(cg.height))*(0.93+0.07*t); let iw = Double(cg.width)*scale, ih = Double(cg.height)*scale; ctx.draw(cg,in:CGRect(x:(Double(w)-iw)/2,y:(Double(h)-ih)/2,width:iw,height:ih))
                    if horror { let colors = [UIColor.clear.cgColor,UIColor.black.withAlphaComponent(0.58).cgColor] as CFArray; if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0,1]) { let center = CGPoint(x:w/2,y:h/2); ctx.drawRadialGradient(gradient,startCenter:center,startRadius:100,endCenter:center,endRadius:720,options:[.drawsAfterEndLocation]) } }
                    return adaptor.append(p, withPresentationTime: timestamp)
                }; guard ok else { throw writer.error ?? StudioError(message: "تعذر كتابة إطار") }; frame += 1
            }
        }
        input.markAsFinished(); await writer.finishWriting(); guard writer.status == .completed else { throw writer.error ?? StudioError(message: "فشل التصدير") }
        if !horror && voices.allSatisfy({$0 == nil}) { try FileManager.default.moveItem(at: silent, to: output); return output }
        let composition = AVMutableComposition(), video = AVURLAsset(url: silent), total = try await video.load(.duration)
        guard let source = try await video.loadTracks(withMediaType: .video).first, let target = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw StudioError(message: "تعذر دمج الفيديو") }; try target.insertTimeRange(CMTimeRange(start: .zero,duration:total),of:source,at:.zero)
        var params: [AVAudioMixInputParameters] = []
        if horror {
            let bed = dir.appendingPathComponent("ambience.wav"); try HorrorAudio.wav(seconds: total.seconds+0.1).write(to: bed); let asset = AVURLAsset(url: bed)
            if let source = try await asset.loadTracks(withMediaType: .audio).first, let track = composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid) { try track.insertTimeRange(CMTimeRange(start:.zero,duration:total),of:source,at:.zero); let p = AVMutableAudioMixInputParameters(track:track); p.setVolume(0.4,at:.zero); params.append(p) }
        }
        if !voices.allSatisfy({$0 == nil}), let track = composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid) {
            var start = CMTime.zero
            for i in images.indices { if let url = voices[i] { let asset = AVURLAsset(url:url); if let source = try await asset.loadTracks(withMediaType:.audio).first { let d = try await asset.load(.duration); try track.insertTimeRange(CMTimeRange(start:.zero,duration:d),of:source,at:start) } }; start = CMTimeAdd(start,CMTime(seconds:durations[i],preferredTimescale:600)) }
            let p = AVMutableAudioMixInputParameters(track:track); p.setVolume(1,at:.zero); params.append(p)
        }
        let mix = AVMutableAudioMix(); mix.inputParameters = params; guard let session = AVAssetExportSession(asset:composition,presetName:AVAssetExportPresetHighestQuality) else { throw StudioError(message:"تعذر إنشاء الملف النهائي") }; session.outputURL=output; session.outputFileType = .mp4; session.audioMix = mix; session.shouldOptimizeForNetworkUse = true; progress("دمج الصوت والفيديو…"); await session.export(); guard session.status == .completed else { throw session.error ?? StudioError(message:"فشل دمج الصوت") }; return output
    }
}
