import Foundation

// JSONEncoder/JSONDecoder 不是并发安全的：encode/decode 过程会修改实例内部的可变状态
// (container 栈等)。getHierarchySnapshot 等异步路径(如 WebViewTreeCollector 的
// evaluateJavaScript 完成回调)会脱离 WebSocketServer 自身的串行 queue,在其它线程上
// 触发编解码,与串行 queue 上同时进行的编解码竞争同一个共享单例,曾导致 EXC_BAD_ACCESS。
// 因此这里不复用 encoder/decoder 实例,每次调用都新建,彻底消除跨线程共享可变状态。
public enum MessageCodec {
    public static func decodeRequest(_ data: Data) throws -> WsRequest {
        try JSONDecoder().decode(WsRequest.self, from: data)
    }

    public static func encodeResponse<Result: Encodable>(tag: Int, result: Result) throws -> Data {
        let response = WsResponse(tag: tag, result: result)
        return result is DisplayTreePayload ? try encodeOnTreeStack(response) : try JSONEncoder().encode(response)
    }

    public static func encodeError(tag: Int, code: String, message: String) throws -> Data {
        try JSONEncoder().encode(WsResponse<EmptyResult>(tag: tag, error: WsError(code: code, message: message)))
    }

    public static func encodeEvent<DataPayload: Encodable>(event: String, data: DataPayload) throws -> Data {
        let envelope = WsEventEnvelope(event: event, data: data)
        return data is DisplayTreePayload ? try encodeOnTreeStack(envelope) : try JSONEncoder().encode(envelope)
    }

    /// 视图树的编码线程栈。JSONEncoder 按树深递归，每层是 DisplayItem 的 encode 帧加 Foundation 自己的容器帧，
    /// 吃多少栈由系统的 Foundation 与构建配置决定、SDK 管不了：iOS 27.1 模拟器的 Debug 构建上，32 层
    /// （hierarchyEncodingMaxLevels）在 512 KB 的 GCD 工作线程栈上就撞了保护页。8 MB 给 32 层留十几倍余量，
    /// 也罩住不走层数上限的 ViewDetailResult；只用到的页才占内存。
    static let treeEncodingStackSize = 8 << 20

    /// 在栈够大的专用线程上编码视图树，调用方照旧同步拿结果。每次新起线程：带树的消息一秒几条，
    /// 起线程的开销与编码本身比可以忽略，也不让一条常驻线程排队挡住并发的连接。
    static func encodeOnTreeStack<Value: Encodable>(_ value: Value) throws -> Data {
        let outcome = TreeEncodingOutcome()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            outcome.result = Result { try JSONEncoder().encode(value) }
            done.signal()
        }
        thread.name = "FacetSDK.treeEncoding"
        thread.stackSize = treeEncodingStackSize
        thread.start()
        done.wait()
        return try outcome.result!.get()
    }
}

/// 带视图树（`DisplayItem` 及其 subitems）的消息体：编码要按树深递归，走 [MessageCodec.encodeOnTreeStack]。
protocol DisplayTreePayload {}

/// 大栈线程交回的编码结果（semaphore 保证先写后读）。
private final class TreeEncodingOutcome {
    var result: Result<Data, Error>?
}

public struct EmptyResult: Encodable, Equatable {}
