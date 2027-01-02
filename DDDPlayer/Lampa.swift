import Foundation
import Torrent
import UIKit
#if canImport(WebKit)
import WebKit
#endif

/// Lampa (lampa.mx or a user's own copy) in a web view. The page gets `AndroidJS`, the bridge of Lampa's Android app:
/// with it Lampa hands videos and torrents over to this player and its plugins make requests without CORS.
@MainActor
final class Lampa: NSObject, ObservableObject {
    /// The public Lampa (no https); used when the built-in server cannot start.
    static let publicAddress = "http://lampa.mx"
    /// Our own Lampa with our plugins and the Alloha helper runs inside the app.
    static var defaultAddress: String { LocalServer.shared.start()?.absoluteString ?? publicAddress }

    let web: WKWebView
    @Published private(set) var failure: String?
    /// Our plugins in one file (github.com/EdemBey/lampa-torbox). The user can remove them in Lampa's settings.
    private static let plugins = "https://edembey.github.io/lampa-torbox/ultra.js"
    private let address: URL
    private weak var player: Player?
    private let onExit: () -> Void

    /// tvOS does not offer WebKit to apps, though it is there: a future version may remove it.
    static let isAvailable: Bool = {
        #if os(tvOS)
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW)
        return NSClassFromString("WKWebView") != nil
        #else
        return true
        #endif
    }()

    /// "lampa.mx" → http://lampa.mx
    nonisolated static func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "http://" + text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
        return url
    }

    init(address: URL, player: Player, onExit: @escaping () -> Void) {
        self.address = address
        self.player = player
        self.onExit = onExit
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // Lampa takes "lampa_client" for its Android app and "smart tv" for a remote instead of touches
        #if os(tvOS)
        configuration.applicationNameForUserAgent = "smart tv lampa_client"
        #else
        configuration.applicationNameForUserAgent = "Mobile/15E148 lampa_client"
        #endif
        // The copy comes back only into an empty storage, so nothing may write before it
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.restoring(address) + Self.bridge + Self.seeding(address) + Self.tokenFromArguments(),
                         injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(WeakHandler(self), name: "ddd")
        web.navigationDelegate = self
        web.uiDelegate = self
        web.backgroundColor = .black
        web.isOpaque = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        #if DEBUG
        web.isInspectable = true
        #endif
        reload()
    }

    func reload() {
        failure = nil
        web.load(URLRequest(url: address))
    }

    /// A key of the remote; Lampa itself tells a long press from a short one.
    func key(_ code: Int, down: Bool) {
        run("""
            (function(){var e=new KeyboardEvent('\(down ? "keydown" : "keyup")',{bubbles:true,cancelable:true});
            Object.defineProperty(e,'keyCode',{value:\(code)});Object.defineProperty(e,'which',{value:\(code)});
            (document.activeElement||document.body).dispatchEvent(e)})()
            """)
    }

    func back() {
        key(27, down: true)
        key(27, down: false)
    }

    private func run(_ script: String) {
        web.evaluateJavaScript(script, completionHandler: nil)
    }

    /// The position goes back to Lampa: its "Continue watching" and the marks of episodes.
    private func watched(_ item: Playlist.Item) {
        guard let hash = item.hash, item.duration > 0 else { return }
        let percent = Int(item.position / item.duration * 100)
        run("Lampa.Timeline.update(\(Self.json(["hash": hash, "time": item.position, "duration": item.duration, "percent": percent])))")
    }

    // MARK: - Messages of the page

    fileprivate func received(_ message: WKScriptMessage) {
        // A frame of another site must not get at the requests without CORS
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let link = body["url"] as? String ?? ""
        switch type {
        case "play":
            guard let playlist = Playlist(json: body["json"] as? String ?? "", link: link) else { return }
            player?.open(playlist) { [weak self] in self?.watched($0) }
        case "torrent":
            let extra = (body["json"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            let title = (extra?["title"] as? String)?.replacingOccurrences(of: "[LAMPA] ", with: "")
            if let poster = HomePosters.poster(in: extra) { HomePosters.remember([link: poster]) }
            player?.open(torrentAt: link, title: title ?? "")
        case "browse":
            if Playlist.isWeb(link), let url = URL(string: link) {
                // Apple TV has no browser: a phone can take the address from the screen
                UIApplication.shared.open(url) { [weak self] isOpen in if !isOpen { self?.showCode(link) } }
            }
        #if os(tvOS)
        case "type": typeText()
        #endif
        case "exit": onExit()
        case "save": try? Data((body["json"] as? String ?? "").utf8).write(to: Self.backup(address), options: .atomic)
        case "http":
            guard let index = body["index"] as? Int, let json = body["json"] as? String else { return }
            Task {
                let (text, isSuccess) = await LampaRequest.send(json)
                run("dddAnswer(\(index),\(Self.json(text)),\(isSuccess))")
            }
        default: break
        }
    }

    private func showCode(_ link: String) {
        run("""
            (function(link){var box=$('<div style="text-align:center"><div style="width:16em;height:16em;margin:0 auto 1em;padding:1em;background:#fff"></div>'
            +'<div style="word-break:break-all"></div></div>');
            box.children().last().text(link);
            var back=Lampa.Controller.enabled().name;
            Lampa.Modal.open({title:'',html:box,size:'medium',onBack:function(){Lampa.Modal.close();Lampa.Controller.toggle(back)}});
            Lampa.Utils.qrcode(link,box.children().first(),function(){box.children().first().remove()})})(\(Self.json(link)))
            """)
    }

    private func present(_ alert: UIAlertController) {
        guard var top = web.window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        top.present(alert, animated: true)
    }

    #if os(tvOS)
    /// The system's keyboard instead of Lampa's own: it has dictation, and an iPhone nearby can type into it.
    private func typeText() {
        let alert = UIAlertController(title: nil, message: nil, preferredStyle: .alert)
        alert.addTextField()
        alert.addAction(UIAlertAction(title: String(localized: "Done"), style: .default) { [weak self, weak alert] _ in
            guard let text = alert?.textFields?.first?.text, !text.isEmpty else { return }
            self?.run("window.voiceResult&&voiceResult(\(Self.json(text)))")
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        present(alert)
    }
    #endif

    private static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// The number after the dash is what Lampa compares its own requirements with.
    private static let bridge = """
        (function(){
        var answers={};
        function post(type,data){data.type=type;webkit.messageHandlers.ddd.postMessage(data)}
        window.AndroidJS={
        appVersion:function(){return '1.0-1000'},
        openPlayer:function(url,json){post('play',{url:url,json:json||'{}'})},
        openTorrentLink:function(url,json){post('torrent',{url:url,json:json||'{}'});return true},
        openBrowser:function(url){post('browse',{url:url})},
        openYoutube:function(id){post('browse',{url:'https://www.youtube.com/watch?v='+id})},
        exit:function(){post('exit',{})},
        httpReq:function(json,index){post('http',{json:json,index:index})},
        getResp:function(index){var a=answers[index];delete answers[index];return a||''},
        supportsHttpBodyEncoding:function(encoding){return encoding=='base64'},
        clearDefaultPlayer:function(){},updateChannel:function(){},
        voiceStart:function(){post('type',{})},getAdvertisingId:function(){return ''}
        };
        window.dddAnswer=function(index,text,success){answers[index]=text;Lampa.Android.httpCall(index,success?'complite':'error')};
        \(touchDefaults)
        })();
        """

    /// Lampa's plugins and settings are in the page's localStorage, and WebKit keeps it in a folder that a real Apple TV
    /// does not let apps write to. So there is a copy where they may write.
    private static func restoring(_ address: URL) -> String {
        #if os(tvOS)
        let copy = (try? String(contentsOf: backup(address), encoding: .utf8)) ?? "{}"
        return """
            (function(){
            try{
            if(!localStorage.length&&!sessionStorage.getItem('ddd_restored')){
            var copy=JSON.parse(\(json(copy)));Object.keys(copy).forEach(function(k){localStorage.setItem(k,copy[k])})}
            sessionStorage.setItem('ddd_restored','1');
            }catch(e){}
            var timer;
            function save(){clearTimeout(timer);timer=null;
            webkit.messageHandlers.ddd.postMessage({type:'save',json:JSON.stringify(Object.assign({},localStorage))})}
            ['setItem','removeItem','clear'].forEach(function(name){var original=Storage.prototype[name];
            Storage.prototype[name]=function(){var result=original.apply(this,arguments);
            if(this===localStorage&&!timer)timer=setTimeout(save,3000);return result}});
            addEventListener('pagehide',save);
            })();
            """
        #else
        return ""
        #endif
    }

    /// Debug builds: -alohaToken <hex> on launch fills the Alloha token in Lampa, so a TV simulator needs no virtual keyboard.
    private static func tokenFromArguments() -> String {
        #if DEBUG
        let token = (UserDefaults.standard.string(forKey: "alohaToken") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: #"^[0-9a-fA-F]{8,128}$"#, options: .regularExpression) != nil else { return "" }
        return "try{localStorage.setItem('online_mod_alloha_token','\(token)')}catch(e){}"
        #else
        return ""
        #endif
    }

    /// Once, and only for the public Lampa: a user's own server brings its own plugins.
    private static func seeding(_ address: URL) -> String {
        guard address == Lampa.address(publicAddress) else { return "" }
        return """
            (function(){try{
            if(localStorage.getItem('ddd_seeded'))return;
            var list=localStorage.getItem('plugins');
            if(!list||list=='[]')localStorage.setItem('plugins',JSON.stringify([{url:'\(plugins)',status:1}]));
            localStorage.setItem('ddd_seeded','1');
            }catch(e){}})();
            """
    }

    /// Of one site: the settings may have keys that another one must not get.
    static func backup(_ address: URL) -> URL {
        URL.cachesDirectory.appending(path: "lampa-\(address.host() ?? "")-\(address.port ?? 0).json")
    }

    /// Without them Lampa takes an iPad and a phone turned sideways for a TV. The user can change it in Lampa's settings.
    private static var touchDefaults: String {
        #if os(tvOS)
        // WebKit reports touch points here too, and Lampa's defaults.js would take the Apple TV for a phone
        // A text field of a page gets no keyboard here, and Lampa picks one by itself: the keys of Lampa work with the remote
        """
        try{Object.defineProperty(navigator,'maxTouchPoints',{get:function(){return 0}})}catch(e){}
        try{if(!localStorage.getItem('keyboard_type'))localStorage.setItem('keyboard_type','lampa')}catch(e){}
        """
        #else
        """
        try{if(!localStorage.getItem('navigation_type')){localStorage.setItem('navigation_type','touch');
        localStorage.setItem('is_true_mobile','true')}}catch(e){}
        """
        #endif
    }
}

extension Lampa: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled { failure = error.localizedDescription }
    }

    /// The system takes the memory of a page, for example while the app is in the background.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reload() }
}

/// Without these `alert` and `confirm` of a page do nothing.
extension Lampa: WKUIDelegate {
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        ask(message, canCancel: false, frame) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        ask(message, canCancel: true, frame, completionHandler)
    }

    /// WebKit stops the app if nobody answers.
    private func ask(_ message: String, canCancel: Bool, _ frame: WKFrameInfo, _ answer: @escaping (Bool) -> Void) {
        guard frame.isMainFrame, let window = web.window, window.rootViewController != nil else { return answer(false) }
        let reply = Reply(answer)
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in reply.give(true) })
        if canCancel { alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in reply.give(false) }) }
        present(alert)
    }
}

/// Answers "no" when the alert goes away unanswered: UIKit does not show one over a screen that is closing.
private final class Reply {
    private var answer: ((Bool) -> Void)?
    init(_ answer: @escaping (Bool) -> Void) { self.answer = answer }
    func give(_ value: Bool) { answer?(value); answer = nil }
    deinit { answer?(false) }
}

/// WebKit keeps its message handlers forever.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var lampa: Lampa?
    init(_ lampa: Lampa) { self.lampa = lampa }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { lampa?.received(message) }
}

/// Lampa's native request: url, method or type, headers, post_data, timeout, dataType, bodyEncoding, returnHeaders.
enum LampaRequest {
    /// The body, or `{"status":…,"message":…}` of a failure. Runs through libcurl-impersonate (Chrome TLS/HTTP2).
    static func send(_ json: String) async -> (text: String, isSuccess: Bool) {
        guard let options = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let request = request(options), let url = request.url?.absoluteString else {
            return (string(["status": 0, "message": "request error: bad url"]), false)
        }
        let headers = request.allHTTPHeaderFields ?? [:]
        let result = await CurlHTTP.fetch(url: url, method: request.httpMethod ?? "GET", headers: headers,
                                          body: request.httpBody, timeout: request.timeoutInterval,
                                          followRedirects: true, sharedCookies: true)
        if let error = result.error {
            return (string(["status": 0, "message": "request error: \(error)"]), false)
        }
        guard 200..<300 ~= result.status else {
            return (string(["status": result.status, "message": "request error: HTTP \(result.status)"]), false)
        }
        let isBase64 = (options["dataType"] as? String)?.lowercased() == "base64"
        let text = isBase64 ? result.body.base64EncodedString() : String(decoding: result.body, as: UTF8.self)
        guard options["returnHeaders"] as? Bool == true else { return (text, true) }
        var out: [String: Any] = result.headers
        if !result.setCookies.isEmpty {
            out["set-cookie"] = result.setCookies.map { raw -> String in
                let parts = raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                let first = parts.first ?? raw
                if let path = parts.first(where: { $0.lowercased().hasPrefix("path=") }) { return first + "; " + path }
                return first
            }
        }
        return (string(["headers": out, "currentUrl": result.finalURL, "body": text]), true)
    }

    static func request(_ options: [String: Any]) -> URLRequest? {
        guard let link = options["url"] as? String, Playlist.isWeb(link), let url = URL(string: link) else { return nil }
        var request = URLRequest(url: url)
        let timeout = (options["timeout"] as? NSNumber)?.doubleValue ?? 0
        request.timeoutInterval = timeout > 0 ? max(1, timeout / 1000) : 15
        let isBase64 = (options["bodyEncoding"] as? String)?.lowercased() == "base64"
        var body: Data?, type = "application/x-www-form-urlencoded"
        switch options["post_data"] {
        case let text as String where !text.isEmpty:
            body = isBase64 ? Data(base64Encoded: text) : Data(text.utf8)
            if isBase64 { type = "application/octet-stream" } else if text.hasPrefix("{") { type = "application/json" }
        case let object as [String: Any]:
            body = try? JSONSerialization.data(withJSONObject: object)
            type = "application/json"
        default: break // Lampa sends `false` for a GET
        }
        let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
        let method = (options["method"] as? String ?? options["type"] as? String ?? "").uppercased()
        request.httpMethod = methods.contains(method) ? method : body == nil ? "GET" : "POST"
        if let body, !["GET", "HEAD"].contains(request.httpMethod) {
            request.httpBody = body
            request.setValue(options["contentType"] as? String ?? type, forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in options["headers"] as? [String: Any] ?? [:] { request.setValue("\(value)", forHTTPHeaderField: name) }
        return request
    }

    private static func string(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
