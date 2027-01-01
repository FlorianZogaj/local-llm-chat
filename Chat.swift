import AppKit
import WebKit
import Foundation

typealias Object = [String: Any]
let modelName = "qwen3.5:9b"
enum ChatProblem: LocalizedError {
    case reason(String)
    var errorDescription: String? { switch self { case .reason(let s): return s } }
}
final class LocalOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class LocalModel {
    private let client: URLSession
    private var server: Process?
    private var port = 11434
    private var connecting: Task<Void, Error>?
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 240
        config.timeoutIntervalForResource = 3600
        config.httpShouldSetCookies = false
        config.urlCache = nil
        client = URLSession(configuration:config, delegate:LocalOnly(), delegateQueue:nil)
    }
    func shutdown() {
        connecting?.cancel()
        client.invalidateAndCancel()
        if let p=server, p.isRunning { p.terminate() }
    }
    func request(_ endpoint:String) -> URLRequest {
        URLRequest(url: URL(string:"http://127.0.0.1:\(port)/api/"+endpoint)!)
    }
    func available() async -> Bool {
        #if TESTING
        if port == 11434 { return false }
        #endif
        var r=request("tags")
        r.timeoutInterval=2
        guard let (data, response)=try? await client.data(for:r),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let js=try? JSONSerialization.jsonObject(with:data) as? Object,
              let models=js["models"] as? [Object] else {return false}
        return models.contains { ($0["name"] as? String) == modelName && $0["remote_host"] == nil }
    }
    func connect() async throws {
        if let current=connecting { try await current.value; return }
        let attempt=Task<Void, Error> { @MainActor in
            if await self.available() {return}
            try Task.checkCancellation()
            if self.server?.isRunning != true {
                self.port = 11434
                if await self.available() {return}
                let file="/Applications/Ollama.app/Contents/Resources/ollama"
                guard FileManager.default.isExecutableFile(atPath:file) else {
                    throw ChatProblem.reason("Open Ollama or restore Ollama.app to Applications, then try again.")
                }
                let p=Process()
                p.executableURL=URL(fileURLWithPath:file)
                p.arguments=["serve"]
                self.port=Int.random(in:49000...59000)
                p.environment = ["HOME":FileManager.default.homeDirectoryForCurrentUser.path,
                                 "PATH":"/usr/bin:/bin:/usr/sbin:/sbin",
                                 "TMPDIR":NSTemporaryDirectory(),
                                 "OLLAMA_HOST":"127.0.0.1:\(self.port)",
                                 "OLLAMA_NO_CLOUD":"1","OLLAMA_NOPRUNE":"1"]
                p.standardInput=FileHandle.nullDevice
                p.standardOutput=FileHandle.nullDevice
                p.standardError=FileHandle.nullDevice
                try p.run()
                self.server=p
            }
            for _ in 0..<55 {
                try await Task.sleep(nanoseconds:240_000_000)
                if self.server?.isRunning != true {break}
                if await self.available() {return}
            }
            throw ChatProblem.reason("I couldn’t find Qwen 3.5 9B. Open Ollama, then click Retry.")
        }
        connecting=attempt
        defer {connecting=nil}
        try await attempt.value
    }
    func reply(_ messages:[[String:String]], thinking:Bool, output: @escaping (String)->Void) async throws -> (Int,Bool) {
        try await connect()
        try Task.checkCancellation()
        var r=request("chat")
        r.httpMethod="POST"
        r.setValue("application/json", forHTTPHeaderField:"Content-Type")
        let body:Object=["model":modelName,"messages":messages,"think":thinking,"stream":true,
                         "options":["num_ctx": 8192]]
        r.httpBody=try JSONSerialization.data(withJSONObject:body)
        let (bytes, response)=try await client.bytes(for:r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ChatProblem.reason("Ollama couldn’t load Qwen. Close any unused models and retry.")
        }
        var thought=false, pending="", last=Date.distantPast
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let obj=try JSONSerialization.jsonObject(with:Data(line.utf8)) as? Object else {continue}
            if let error=obj["error"] as? String {throw ChatProblem.reason(error)}
            if let message=obj["message"] as? Object {
                if let t=message["thinking"] as? String, !t.isEmpty {thought=true}
                if let txt=message["content"] as? String {pending += txt}
            }
            let done=obj["done"] as? Bool == true
            if !pending.isEmpty && (done || Date().timeIntervalSince(last)>0.045) {
                output(pending)
                pending=""
                last=Date()
            }
            if done {return (obj["eval_count"] as? Int ?? 0,thought)}
        }
        throw ChatProblem.reason("Qwen stopped before finishing. Click Retry to ask again.")
    }
}

@MainActor final class ChatApp: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    var window:NSWindow!
    var view:WKWebView!
    let model=LocalModel()
    var exchange:Task<Void,Never>?
    var activeID:String?
    var storeURL:URL {
        #if TESTING
        if isTest { return URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("work/qchat/test-store/history.json") }
        #endif
        return FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Qwen Chat/Conversations.json")
    }
    var isTest=false
    func installMenu() {
        let bar=NSMenu()
        func submenu(_ title:String, _ entries:[(String,Selector?,String)]) {
            let child=NSMenu(title:title)
            bar.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=child
            for (label, action, key) in entries {
                if label.isEmpty {child.addItem(.separator()); continue}
                let m=child.addItem(withTitle:label, action:action,keyEquivalent:key)
                if ["newThread:", "togglePanel:", "toggleThinking:"].contains(action.map(NSStringFromSelector) ?? "") {m.target=self}
            }
        }
        submenu("Qwen Chat",[("Hide Qwen Chat",#selector(NSApplication.hide(_:)),"h"),("Quit Qwen Chat",#selector(NSApplication.terminate(_:)),"q")])
        submenu("File",[("New Chat",#selector(newThread(_:)),"n"),("Close Window",#selector(NSWindow.performClose(_:)),"w")])
        submenu("Edit",[("Undo",Selector(("undo:")),"z"),("Redo",Selector(("redo:")),"Z"),("",nil,""),("Cut",#selector(NSText.cut(_:)),"x"),("Copy",#selector(NSText.copy(_:)),"c"),("Paste",#selector(NSText.paste(_:)),"v"),("Select All",#selector(NSText.selectAll(_:)),"a")])
        submenu("View",[("Toggle Sidebar",#selector(togglePanel(_:)),"s"),("Toggle Thinking",#selector(toggleThinking(_:)),"t"),("Enter Full Screen",#selector(NSWindow.toggleFullScreen(_:)),"f")])
        bar.items.last?.submenu?.items.first?.keyEquivalentModifierMask = [.command,.control]
        bar.items.last?.submenu?.items.last?.keyEquivalentModifierMask = [.command,.control]
        NSApp.mainMenu=bar
    }
    @objc func newThread(_ sender:Any?) {emit(["type":"new"])}
    @objc func togglePanel(_ sender:Any?) {emit(["type":"panel"])}
    @objc func toggleThinking(_ sender:Any?) {emit(["type":"toggle"])}
    func applicationDidFinishLaunching(_ notification:Notification) {
        installMenu()
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self,name:"local")
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        view=WKWebView(frame:CGRect(x:0,y:0,width:1040,height:724),configuration:config)
        view.navigationDelegate=self
        view.allowsBackForwardNavigationGestures=false
        window=NSWindow(contentRect:view.frame,styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title="Qwen Chat"
        window.contentMinSize=NSSize(width:560,height:475)
        window.contentView=view
        window.center()
        #if TESTING
        isTest=true
        #endif
        if !isTest {window.setFrameAutosaveName("QwenChatWindow")}
        window.makeKeyAndOrderFront(nil)
        if !isTest {NSApp.activate(ignoringOtherApps:true)}
        let page=Bundle.main.url(forResource:"index",withExtension:"html")!
        view.loadFileURL(page,allowingReadAccessTo:page.deletingLastPathComponent())
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void){
        let file=action.request.url
        decisionHandler(file?.isFileURL == true && file?.lastPathComponent=="index.html" && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
    func applicationWillTerminate(_ note:Notification) {exchange?.cancel();model.shutdown()}
    func emit(_ data:Object){
        view.callAsyncJavaScript("window.receive(eventData)",arguments:["eventData":data],in:nil,in:.page){ result in
            if case let .failure(error)=result {NSLog("UI error: %@",error.localizedDescription)}
        }
    }
    func userContentController(_ controller: WKUserContentController, didReceive m:WKScriptMessage) {
        guard m.frameInfo.isMainFrame, let obj=m.body as? Object, let op=obj["op"] as? String else {return}
        switch op {
        case "ready":
            var state:Object=[:]
            if !isTest, let data=try? Data(contentsOf:storeURL), let local=try? JSONSerialization.jsonObject(with:data) as? Object {state=local}
            emit(["type":"load","state":state])
            Task {
                do {try await model.connect();emit(["type":"ready"])
                    #if TESTING
                    await verify()
                    #endif
                } catch {emit(["type":"unavailable","error":error.localizedDescription]); if isTest {print(error);NSApp.terminate(nil)}}
            }
        case "reconnect":
            Task {
                do {try await model.connect();emit(["type":"ready"])}
                catch {emit(["type":"unavailable","error":error.localizedDescription])}
            }
        case "copy":
            if let text=obj["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text,forType:.string)
            }
        case "save":
            guard let local=obj["state"] as? Object else {return}
            do {
                try FileManager.default.createDirectory(at:storeURL.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try JSONSerialization.data(withJSONObject:local).write(to:storeURL,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:storeURL.path)
            } catch {emit(["type":"saveError"])}
        case "cancel":
            activeID=nil;exchange?.cancel();exchange=nil
        case "ask":
            guard let id=obj["id"] as? String, let raw=obj["messages"] as? [[String:String]], let thinking=obj["thinking"] as? Bool else {return}
            let messages=raw.filter {["user","assistant"].contains($0["role"] ?? "") && $0["content"] != nil}
            guard !messages.isEmpty else {return}
            exchange?.cancel()
            activeID=id
            exchange=Task { [weak self] in
                guard let self else {return}
                do{
                    let info = try await model.reply(messages,thinking:thinking){ [weak self] content in
                        guard self?.activeID==id else {return}
                        self?.emit(["type":"part","id":id,"content":content])
                    }
                    guard activeID==id else {return}
                    emit(["type":"done","id":id])
                    #if TESTING
                    print("Verified native stream, think=\(thinking), model used thinking=\(info.1), tokens=\(info.0)")
                    #endif
                    _=info
                } catch {
                    if activeID==id && !Task.isCancelled {emit(["type":"failed","id":id,"error":error.localizedDescription])}
                }
            }
        default:break
        }
    }
    #if TESTING
    func shot(_ label:String) async throws {
        try await Task.sleep(nanoseconds:450_000_000)
        let img=try await view.takeSnapshot(configuration:nil)
        let bitmap=NSBitmapImageRep(data:img.tiffRepresentation!)!
        let path=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("work/qchat/"+label+".png")
        try bitmap.representation(using:.png,properties:[:])!.write(to:path)
    }
    func verify() async {
        do {
            try await shot("home")
            let check=try await view.callAsyncJavaScript("return await window.verifyApp()",arguments:[:],in:nil,contentWorld:.page)
            print("Tests:",check ?? "nil")
            try await shot("conversation")
            let saved=try JSONSerialization.jsonObject(with:Data(contentsOf:storeURL)) as! Object
            let sessions=saved["chats"] as! [Object]
            precondition(sessions.count==2 && saved["thinking"] as? Bool == false)
            print("History read back successfully with two independent conversations")
        } catch {print("Test error",error)}
        NSApp.terminate(nil)
    }
    #endif
}
@main struct Start {
    @MainActor static func main() {
        let app=NSApplication.shared
        let delegate=ChatApp()
        app.delegate=delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate){app.run()}
    }
}
