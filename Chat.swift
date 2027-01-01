import AppKit
import WebKit
import Foundation

typealias Object = [String: Any]
enum ChatProblem: LocalizedError {
    case reason(String)
    var errorDescription: String? { switch self { case .reason(let s): return s } }
}
final class LocalOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
/// A session that only ever talks to servers on this Mac: no proxy, no cookies, no cache, no redirects.
func localSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.timeoutIntervalForRequest = 240
    config.timeoutIntervalForResource = 3600
    config.httpShouldSetCookies = false
    config.urlCache = nil
    return URLSession(configuration:config, delegate:LocalOnly(), delegateQueue:nil)
}

/// A model the app can chat with, and which local server runs it.
struct ModelChoice {
    enum Server { case ollama, litert }
    let id: String      // saved with the chat history and sent by the interface
    let name: String    // what the server calls the model
    let label: String   // shown in the header, e.g. "Qwen 3.5"
    let badge: String   // shown next to the label, e.g. "9B"
    let note: String    // one line under the name in the model menu
    let budget: Int     // characters of conversation the interface may send per request
    let server: Server
    var ui: Object { ["id":id,"label":label,"badge":badge,"note":note,"budget":budget] }
}
/// The first entry is the default. Budgets leave room for the answer inside each model's context:
/// 8K tokens for the 9B model, 32K tokens for Qwen4 (set in ~/.litert-lm/config.json).
let modelChoices = [
    ModelChoice(id:"qwen3.5-9b", name:"qwen3.5:9b", label:"Qwen 3.5", badge:"9B", note:"Fast and light on memory", budget:29000, server:.ollama),
    ModelChoice(id:"qwen4-35b", name:"qwen4-q3", label:"Qwen4", badge:"35B", note:"Smarter, heavy on memory", budget:80000, server:.litert),
]

@MainActor protocol ModelServer: AnyObject {
    /// Starts the server if needed and waits until the model can answer.
    func connect() async throws
    /// Streams one reply. Returns how many tokens were written and whether the model reasoned first.
    func reply(_ messages:[[String:String]], thinking:Bool, output: @escaping (String)->Void) async throws -> (Int,Bool)
    /// Frees the model's memory so that another model can load.
    func release() async
    /// Stops whatever this app started. Called when the app quits.
    func shutdown()
}

/// Runs a model through Ollama, reusing the Ollama app's server when it is open.
@MainActor final class OllamaServer: ModelServer {
    private let modelName: String
    private let client = localSession()
    private var server: Process?
    private var port = 11434
    private var connecting: Task<Void, Error>?
    init(_ name:String) { modelName=name }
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
    func release() async {
        if let p=server {
            // This app started the server, so stopping it frees the model.
            server=nil
            if p.isRunning {p.terminate()}
            for _ in 0..<100 where p.isRunning {try? await Task.sleep(nanoseconds:50_000_000)}
            return
        }
        // The Ollama app's own server stays open; ask it to unload the model now instead of after its idle timeout.
        guard await available() else {return}
        var r=request("generate")
        r.httpMethod="POST"
        r.timeoutInterval=10
        r.setValue("application/json", forHTTPHeaderField:"Content-Type")
        r.httpBody=try? JSONSerialization.data(withJSONObject:["model":modelName,"keep_alive":0] as Object)
        _=try? await client.data(for:r)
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

/// Runs a model through Google's LiteRT-LM, which serves an OpenAI-style API.
/// The app starts `litert-lm serve` itself and stops it when the model is no longer needed,
/// because the server keeps the whole model in memory for as long as it runs.
@MainActor final class LiteRTServer: ModelServer {
    private let modelName: String
    private let client = localSession()
    private var server: Process?
    private var port = 9379
    private var warm = false
    private var connecting: Task<Void, Error>?
    init(_ name:String) { modelName=name }

    /// Runs the server and stops it as soon as this app is gone, even after a crash or a force quit,
    /// so that a model this large is never left running without a window.
    /// Arguments: $1 the litert-lm tool, $2 the port, $3 this app's process ID.
    private static let launcher = """
    "$1" serve --port "$2" &
    child=$!
    trap 'kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; exit 0' TERM INT HUP
    ( while kill -0 "$3" 2>/dev/null && kill -0 "$child" 2>/dev/null; do sleep 2; done
      kill "$child" 2>/dev/null ) &
    wait "$child"
    """
    private static func message(in data:Data) -> String? {
        guard let js=try? JSONSerialization.jsonObject(with:data) as? Object, let e=js["error"] as? Object else {return nil}
        return e["message"] as? String
    }
    private func request(_ path:String) -> URLRequest {
        URLRequest(url: URL(string:"http://127.0.0.1:\(port)/v1/"+path)!)
    }
    private func available() async -> Bool {
        #if TESTING
        if port == 9379 { return false }
        #endif
        var r=request("models")
        r.timeoutInterval=2
        guard let (data, response)=try? await client.data(for:r),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let js=try? JSONSerialization.jsonObject(with:data) as? Object,
              let models=js["data"] as? [Object] else {return false}
        return models.contains { ($0["id"] as? String) == modelName }
    }
    private func start() async throws {
        if server?.isRunning != true {
            // A server someone already started on the standard port is reused and left running afterwards.
            port=9379
            warm=false
            if await available() {return}
            let tool=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/litert-lm").path
            guard FileManager.default.isExecutableFile(atPath:tool) else {
                throw ChatProblem.reason("Qwen4 needs LiteRT-LM, which isn’t installed at ~/.local/bin/litert-lm.")
            }
            let p=Process()
            p.executableURL=URL(fileURLWithPath:"/bin/sh")
            port=Int.random(in:49000...59000)
            p.arguments=["-c",Self.launcher,"sh",tool,String(port),String(ProcessInfo.processInfo.processIdentifier)]
            p.environment = ["HOME":FileManager.default.homeDirectoryForCurrentUser.path,
                             "PATH":"/usr/bin:/bin:/usr/sbin:/sbin",
                             "TMPDIR":NSTemporaryDirectory(),
                             "PYTHONUTF8":"1"]
            p.standardInput=FileHandle.nullDevice
            p.standardOutput=FileHandle.nullDevice
            p.standardError=FileHandle.nullDevice
            try p.run()
            server=p
        }
        for _ in 0..<125 {
            try await Task.sleep(nanoseconds:240_000_000)
            if server?.isRunning != true {break}
            if await available() {return}
        }
        throw ChatProblem.reason("Qwen4 didn’t start. Click Retry to try again.")
    }
    /// The server loads the model on its first request, which can take most of a minute after a restart.
    /// Doing that here keeps the wait on the "Loading" status instead of on the first question.
    private func warmUp() async throws {
        var r=request("chat/completions")
        r.httpMethod="POST"
        r.setValue("application/json", forHTTPHeaderField:"Content-Type")
        let body:Object=["model":modelName,"reasoning_effort":"none",
                         "messages":[["role":"user","content":"Reply with the single word: ok"]]]
        r.httpBody=try JSONSerialization.data(withJSONObject:body)
        let (data, response)=try await client.data(for:r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ChatProblem.reason(Self.message(in:data) ?? "Qwen4 couldn’t load. Close other apps to free memory, then retry.")
        }
    }
    func connect() async throws {
        if let current=connecting { try await current.value; return }
        let attempt=Task<Void, Error> { @MainActor in
            if !(await self.available()) {
                try Task.checkCancellation()
                try await self.start()
            }
            if !self.warm {
                try await self.warmUp()
                self.warm=true
            }
        }
        connecting=attempt
        defer {connecting=nil}
        try await attempt.value
    }
    func release() async {
        warm=false
        guard let p=server else {return}
        server=nil
        if p.isRunning {p.terminate()}
        // The launcher exits only after the server has, so this waits until the memory is free.
        for _ in 0..<100 where p.isRunning {try? await Task.sleep(nanoseconds:50_000_000)}
    }
    func shutdown() {
        connecting?.cancel()
        client.invalidateAndCancel()
        if let p=server, p.isRunning { p.terminate() }
    }
    func reply(_ messages:[[String:String]], thinking:Bool, output: @escaping (String)->Void) async throws -> (Int,Bool) {
        try await connect()
        try Task.checkCancellation()
        var r=request("chat/completions")
        r.httpMethod="POST"
        r.setValue("application/json", forHTTPHeaderField:"Content-Type")
        let body:Object=["model":modelName,"messages":messages,"stream":true,
                         "stream_options":["include_usage":true],
                         "reasoning_effort":thinking ? "medium" : "none"]
        r.httpBody=try JSONSerialization.data(withJSONObject:body)
        let (bytes, response)=try await client.bytes(for:r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            var data=Data()
            for try await byte in bytes { data.append(byte); if data.count > 65536 {break} }
            throw ChatProblem.reason(Self.message(in:data) ?? "Qwen4 couldn’t answer. Close other apps to free memory, then retry.")
        }
        // The reply arrives as server-sent events: lines of `data: {json}`, ending with `data: [DONE]`.
        var tokens=0, reasoned=false, finished=false, pending="", last=Date.distantPast
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else {continue}
            let payload=line.dropFirst(5).trimmingCharacters(in:.whitespaces)
            if payload == "[DONE]" {break}
            guard let obj=try? JSONSerialization.jsonObject(with:Data(payload.utf8)) as? Object else {continue}
            if let error=obj["error"] as? Object {
                throw ChatProblem.reason(error["message"] as? String ?? "Qwen4 stopped with an error.")
            }
            if let usage=obj["usage"] as? Object {
                tokens=usage["completion_tokens"] as? Int ?? tokens
                if let detail=usage["completion_tokens_details"] as? Object, (detail["reasoning_tokens"] as? Int ?? 0) > 0 {reasoned=true}
            }
            if let choice=(obj["choices"] as? [Object])?.first {
                if let txt=(choice["delta"] as? Object)?["content"] as? String {pending += txt}
                if choice["finish_reason"] is String {finished=true}
            }
            if !pending.isEmpty && (finished || Date().timeIntervalSince(last)>0.045) {
                output(pending)
                pending=""
                last=Date()
            }
        }
        if !pending.isEmpty {output(pending)}
        guard finished else {throw ChatProblem.reason("Qwen4 stopped before finishing. Click Retry to ask again.")}
        return (tokens,reasoned)
    }
}

@MainActor final class ChatApp: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    var window:NSWindow!
    var view:WKWebView!
    let servers:[String:any ModelServer] = Dictionary(uniqueKeysWithValues: modelChoices.map { choice in
        (choice.id, choice.server == .ollama ? OllamaServer(choice.name) as any ModelServer : LiteRTServer(choice.name))
    })
    var selected=modelChoices[0].id
    var activation:Task<Void,Error>?
    var exchange:Task<Void,Never>?
    var activeID:String?
    var storeURL:URL {
        #if TESTING
        if isTest { return URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("test-store/history.json") }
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
        let models=NSMenu(title:"Model")
        bar.addItem(withTitle:"Model",action:nil,keyEquivalent:"").submenu=models
        for (index, choice) in modelChoices.enumerated() {
            let m=models.addItem(withTitle:"Use \(choice.label) \(choice.badge)",action:#selector(chooseModel(_:)),keyEquivalent:String(index+1))
            m.target=self
            m.tag=index
        }
        NSApp.mainMenu=bar
    }
    @objc func newThread(_ sender:Any?) {emit(["type":"new"])}
    @objc func togglePanel(_ sender:Any?) {emit(["type":"panel"])}
    @objc func toggleThinking(_ sender:Any?) {emit(["type":"toggle"])}
    @objc func chooseModel(_ sender:NSMenuItem) {emit(["type":"model","id":modelChoices[sender.tag].id])}
    /// Makes `id` the model in use. Every other model is released first, because two models don't fit in memory together.
    @discardableResult func activate(_ id:String) -> Task<Void,Error> {
        let previous=activation
        selected=id
        let task=Task<Void,Error> { @MainActor in
            _=await previous?.result
            for (key, server) in self.servers where key != id {await server.release()}
            try await self.servers[id]!.connect()
        }
        activation=task
        return task
    }
    /// Tells the interface how an activation ended, unless another model was picked in the meantime.
    func announce(_ id:String, _ task:Task<Void,Error>) {
        Task {
            do {
                try await task.value
                if selected==id {emit(["type":"ready","model":id])}
            } catch {
                if selected==id {emit(["type":"unavailable","model":id,"error":error.localizedDescription])}
            }
        }
    }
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
    func applicationWillTerminate(_ note:Notification) {
        exchange?.cancel()
        for server in servers.values {server.shutdown()}
    }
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
            if let saved=state["model"] as? String, servers[saved] != nil {selected=saved}
            emit(["type":"load","state":state,"models":modelChoices.map(\.ui),"model":selected])
            let id=selected, task=activate(id)
            Task {
                do {try await task.value
                    if selected==id {emit(["type":"ready","model":id])}
                    #if TESTING
                    await verify()
                    #endif
                } catch {emit(["type":"unavailable","model":id,"error":error.localizedDescription]); if isTest {print(error);NSApp.terminate(nil)}}
            }
        case "reconnect":
            announce(selected,activate(selected))
        case "select":
            guard let id=obj["model"] as? String, servers[id] != nil else {return}
            activeID=nil;exchange?.cancel();exchange=nil
            announce(id,activate(id))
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
            if let wanted=obj["model"] as? String, servers[wanted] != nil, wanted != selected {activate(wanted)}
            let server=servers[selected]!, switching=activation
            exchange=Task { [weak self] in
                guard let self else {return}
                do{
                    // Wait for a model switch to settle. If it failed, reply() connects again and reports why.
                    _=await switching?.result
                    let info = try await server.reply(messages,thinking:thinking){ [weak self] content in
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
        let path=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(label+".png")
        try bitmap.representation(using:.png,properties:[:])!.write(to:path)
    }
    func verify() async {
        do {
            try await shot("home")
            _=try await view.callAsyncJavaScript("modelMenu(true)",arguments:[:],in:nil,contentWorld:.page)
            try await shot("models")
            _=try await view.callAsyncJavaScript("modelMenu(false)",arguments:[:],in:nil,contentWorld:.page)
            let check=try await view.callAsyncJavaScript("return await window.verifyApp()",arguments:[:],in:nil,contentWorld:.page)
            print("Tests:",check ?? "nil")
            try await shot("conversation")
            let saved=try JSONSerialization.jsonObject(with:Data(contentsOf:storeURL)) as! Object
            let sessions=saved["chats"] as! [Object]
            precondition(sessions.count==2 && saved["thinking"] as? Bool == false)
            precondition(saved["model"] as? String == modelChoices[1].id)
            print("History read back successfully with two independent conversations and the chosen model")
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
