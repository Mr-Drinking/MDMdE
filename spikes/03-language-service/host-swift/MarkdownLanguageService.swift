// 在 App 里承载 dist/mdls.js 的宿主示例：一个串行队列上的 JSContext。【未编译验证】
// JS 侧的接口见 ../src/bridge.js；这里只做四件事：提供文件访问、初始化、转发调用、通知文件变化。
//
// 关于 URI：以 JS 侧的规范形式为准（非 ASCII 字符和部分符号按百分号编码）。
// Swift 侧一律用 URL(string:) 解析后再使用，不要拿 URI 字符串做相等比较。

import Foundation
import JavaScriptCore

final class MarkdownLanguageService {
    private let queue = DispatchQueue(label: "markdown-language-service")
    private var context: JSContext!
    private let root: URL

    /// bundleScript：打进 App 包的 mdls.js。workspaceRoot：工作区文件夹（调用方负责保持安全作用域访问）。
    init(workspaceRoot: URL, bundleScript: URL) throws {
        root = workspaceRoot
        let source = try String(contentsOf: bundleScript, encoding: .utf8)
        queue.sync {
            context = JSContext(virtualMachine: JSVirtualMachine())
            context.exceptionHandler = { _, value in
                print("语言服务脚本异常：", value?.toString() ?? "未知")
            }
            installHost()
            context.evaluateScript(source, withSourceURL: bundleScript)
            context.objectForKeyedSubscript("MDLS")
                .invokeMethod("init", withArguments: [["rootUri": workspaceRoot.absoluteString]])
        }
    }

    private func installHost() {
        let fileManager = FileManager.default
        let root = self.root

        let readFile: @convention(block) (String) -> Any = { uri in
            guard let url = URL(string: uri),
                  let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) else { return NSNull() }
            return text
        }
        let stat: @convention(block) (String) -> Int = { uri in
            guard let url = URL(string: uri) else { return 0 }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
            return isDirectory.boolValue ? 2 : 1
        }
        let readDirectory: @convention(block) (String) -> [[Any]] = { uri in
            guard let url = URL(string: uri),
                  let items = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
            return items.map { item in
                let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return [item.lastPathComponent, isDirectory]
            }
        }
        let listMarkdownFiles: @convention(block) () -> [String] = {
            var result: [String] = []
            guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return result }
            for case let url as URL in enumerator where ["md", "markdown"].contains(url.pathExtension.lowercased()) {
                result.append(url.absoluteString)
            }
            return result
        }

        let host = JSValue(newObjectIn: context)!
        host.setObject(readFile, forKeyedSubscript: "readFile" as NSString)
        host.setObject(stat, forKeyedSubscript: "stat" as NSString)
        host.setObject(readDirectory, forKeyedSubscript: "readDirectory" as NSString)
        host.setObject(listMarkdownFiles, forKeyedSubscript: "listMarkdownFiles" as NSString)
        context.setObject(host, forKeyedSubscript: "MDLSHost" as NSString)
    }

    /// 统一入口。method 取值见 bridge.js 的 methods：completions、renameFiles、outline、diagnostics、
    /// links、references、fileReferences、workspaceSymbols。结果是 JSON 数据，回调在服务队列上执行。
    func call(_ method: String, params: [String: Any], completion: @escaping (Result<Data, Error>) -> Void) {
        queue.async { [self] in
            guard let body = try? JSONSerialization.data(withJSONObject: params),
                  let json = String(data: body, encoding: .utf8) else {
                completion(.failure(ServiceError.badParameters))
                return
            }
            let callback: @convention(block) (JSValue, JSValue) -> Void = { error, result in
                if !error.isNull, !error.isUndefined {
                    completion(.failure(ServiceError.script(error.toString() ?? "")))
                } else {
                    completion(.success(Data((result.toString() ?? "null").utf8)))
                }
            }
            context.objectForKeyedSubscript("MDLS")
                .invokeMethod("call", withArguments: [method, json, unsafeBitCast(callback, to: AnyObject.self)])
        }
    }

    /// 文件内容变化（保存后，或把未保存的缓冲区内容直接传进来）
    func didChange(_ url: URL, text: String? = nil) {
        queue.async { [self] in
            let arguments: [Any] = text.map { [url.absoluteString, $0] } ?? [url.absoluteString]
            context.objectForKeyedSubscript("MDLS").invokeMethod("didChange", withArguments: arguments)
        }
    }

    /// 改名或移动完成之后调用，返回需要同步修改的引用（JSON）。
    func renamed(from old: URL, to new: URL, completion: @escaping (Result<Data, Error>) -> Void) {
        queue.async { [self] in
            let service = context.objectForKeyedSubscript("MDLS")
            service?.invokeMethod("didDelete", withArguments: [old.absoluteString])
            service?.invokeMethod("didCreate", withArguments: [new.absoluteString])
        }
        call("renameFiles", params: ["renames": [["oldUri": old.absoluteString, "newUri": new.absoluteString]]], completion: completion)
    }

    enum ServiceError: Error {
        case badParameters
        case script(String)
    }
}
