import UIKit
import WebKit
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = Main()
        window?.makeKeyAndVisible()
        return true
    }
}

class Main: UIViewController, WKScriptMessageHandler, UIDocumentPickerDelegate {
    var web: WKWebView!
    var player: Player?
    var queue: [[String: Any]] = []
    var index = 0
    var shuffle = false
    var repeatMode = 0
    var timer: Timer?
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let js = """
        const send=(...a)=>webkit.messageHandlers.n.postMessage(a);
        window._s='';
        window.Android={pickFiles(){send('pick')},pickFolder(){send('folder')},saveM3u(){},loadM3u(){},
        setQueue(j,u){send('queue',j,u)},command(c,v){send(c,v||0)},state:()=>window._s,spectrum:()=>'',
        settings(j){send('settings',j)},art:()=>'',lyrics:()=>'',mini(){}};
        addEventListener('DOMContentLoaded',()=>document.querySelectorAll('[onclick*="mini"]').forEach(e=>e.style.display='none'));
        """
        let c = WKWebViewConfiguration()
        c.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        c.userContentController.add(self, name: "n")
        web = WKWebView(frame: .zero, configuration: c)
        web.isOpaque = false
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([web.topAnchor.constraint(equalTo: g.topAnchor), web.bottomAnchor.constraint(equalTo: g.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: g.leadingAnchor), web.trailingAnchor.constraint(equalTo: g.trailingAnchor)])
        if let u = Bundle.main.url(forResource: "index", withExtension: "html") { web.loadFileURL(u, allowingReadAccessTo: u) }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        remote()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.push() }
    }

    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let a = m.body as? [Any], let cmd = a.first as? String else { return }
        switch cmd {
        case "pick", "folder":
            let p = UIDocumentPickerViewController(forOpeningContentTypes: cmd == "pick" ? [.audio] : [.folder], asCopy: cmd == "pick")
            p.allowsMultipleSelection = true
            p.delegate = self
            present(p, animated: true)
        case "queue":
            guard a.count > 2, let j = a[1] as? String, let start = a[2] as? String,
                  let q = (try? JSONSerialization.jsonObject(with: Data(j.utf8))) as? [[String: Any]] else { return }
            let current = queue.indices.contains(index) ? queue[index]["u"] as? String : nil
            queue = q
            let want = start.isEmpty ? current : start
            index = q.firstIndex { $0["u"] as? String == want } ?? 0
            if !start.isEmpty { play() }
        case "settings":
            guard a.count > 1, let j = a[1] as? String,
                  let o = (try? JSONSerialization.jsonObject(with: Data(j.utf8))) as? [String: Any] else { return }
            Dsp.shared.apply(o)
            shuffle = o["shuffle"] as? Bool ?? false
            repeatMode = o["repeat"] as? Int ?? 0
        case "toggle": toggle()
        case "next": step(1)
        case "prev": step(-1)
        case "stop": player?.stop(); player?.currentTime = 0
        case "clear": player?.stop(); player = nil; queue = []
        case "seek":
            if a.count > 1, let ms = a[1] as? Double { player?.currentTime = ms / 1000 }
        default: break
        }
        push()
    }

    func play() {
        guard queue.indices.contains(index), let name = queue[index]["u"] as? String else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.stop()
        player = Player(url: docs.appendingPathComponent(name))
        player?.onEnd = { [weak self] in self?.finished() }
        player?.play()
        push()
    }
    func toggle() {
        if let p = player { if p.isPlaying { p.pause() } else { p.play() } } else { play() }
        push()
    }
    func step(_ d: Int) {
        if queue.isEmpty { return }
        index = shuffle ? Int.random(in: 0..<queue.count) : (index + d + queue.count) % queue.count
        play()
    }
    // repeat: assumes 0 = off, 2 = one track, otherwise all
    func finished() {
        if repeatMode == 2 { play() }
        else if repeatMode != 0 || shuffle || index + 1 < queue.count { step(1) }
    }

    func push() {
        let t = queue.indices.contains(index) ? queue[index] : [:]
        let title = t["t"] as? String ?? "", artist = t["a"] as? String ?? ""
        let pos = player?.currentTime ?? 0, dur = player?.duration ?? 0, on = player?.isPlaying ?? false
        let s: [String: Any] = ["u": player == nil ? "" : t["u"] as? String ?? "", "p": on,
            "pos": Int(pos * 1000), "dur": Int(dur * 1000), "title": title, "artist": artist]
        if let d = try? JSONSerialization.data(withJSONObject: s), let j = String(data: d, encoding: .utf8),
           let q = try? JSONSerialization.data(withJSONObject: [j]), let lit = String(data: q, encoding: .utf8) {
            web.evaluateJavaScript("window._s=\(lit)[0]", completionHandler: nil)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = player == nil ? nil : [
            MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: artist, MPMediaItemPropertyPlaybackDuration: dur,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: pos, MPNowPlayingInfoPropertyPlaybackRate: on ? 1.0 : 0.0]
    }

    func remote() {
        let r = MPRemoteCommandCenter.shared()
        for c in [r.playCommand, r.pauseCommand, r.togglePlayPauseCommand] {
            c.addTarget { [weak self] _ in self?.toggle(); return .success }
        }
        r.nextTrackCommand.addTarget { [weak self] _ in self?.step(1); return .success }
        r.previousTrackCommand.addTarget { [weak self] _ in self?.step(-1); return .success }
    }

    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var out: [[String: Any]] = []
        var files: [URL] = []
        for u in urls {
            _ = u.startAccessingSecurityScopedResource()
            if u.hasDirectoryPath, let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil) {
                let exts = ["mp3", "m4a", "aac", "wav", "flac", "aif", "aiff", "caf"]
                files += e.compactMap { $0 as? URL }.filter { exts.contains($0.pathExtension.lowercased()) }
            } else { files.append(u) }
        }
        defer { urls.forEach { $0.stopAccessingSecurityScopedResource() } }
        for url in files {
            let name = url.lastPathComponent
            let dest = docs.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: dest.path) { try? FileManager.default.copyItem(at: url, to: dest) }
            let asset = AVURLAsset(url: dest)
            func meta(_ k: AVMetadataKey) -> String? { asset.commonMetadata.first { $0.commonKey == k }?.stringValue }
            let secs = CMTimeGetSeconds(asset.duration)
            out.append(["u": name, "f": name, "t": meta(.commonKeyTitle) ?? url.deletingPathExtension().lastPathComponent,
                "a": meta(.commonKeyArtist) ?? "", "d": secs.isFinite ? Int(secs * 1000) : 0])
        }
        if let d = try? JSONSerialization.data(withJSONObject: out), let j = String(data: d, encoding: .utf8) {
            web.evaluateJavaScript("onTracks(\(j))", completionHandler: nil)
        }
    }
}
