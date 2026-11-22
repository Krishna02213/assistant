import Foundation

protocol CapturePCMReceiver: AnyObject, Sendable {
    func append(_ data: Data, channel: PreviewAudioChannel)
    func fail()
    func clear()
    var byteCount: Int { get }
}

enum ContinuousAudioError: LocalizedError {
    case overflow, stalled, interrupted
    var errorDescription: String? {
        switch self {
        case .overflow: return "Audio stopped because the relay could not keep up. Pending audio was discarded."
        case .stalled: return "An audio source stopped delivering frames. Both sources were stopped."
        case .interrupted: return "Audio authorization changed. Capture stopped; recover the session before retrying."
        }
    }
}

// Two complete one-second frames plus a partial frame per source: <192 KB.
// Failure closes admission and clears audio; callbacks notify only once.
final class ContinuousCaptureInbox: CapturePCMReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private var queues: [PreviewAudioChannel:[Data]] = [:]
    private var partial: [PreviewAudioChannel:Data] = [:]
    private var closed = false
    private var error: ContinuousAudioError?
    private var notified = false
    private let onFailure: (@Sendable () -> Void)?
    init(onFailure: (@Sendable () -> Void)? = nil) { self.onFailure = onFailure }
    private func reject(_ value: ContinuousAudioError) { error = value; queues = [:]; partial = [:] }
    func append(_ data: Data, channel: PreviewAudioChannel) {
        lock.lock()
        defer {
            let notify = error != nil && !notified
            if notify { notified = true }
            lock.unlock()
            if notify { onFailure?() }
        }
        guard !closed, error == nil else { return }
        guard data.count % 2 == 0 else { reject(.interrupted); return }
        var offset = 0
        while offset < data.count {
            let needed = 32_000 - (partial[channel]?.count ?? 0)
            let count = min(needed, data.count - offset)
            partial[channel,default:Data()].append(data.subdata(in:offset..<(offset+count)))
            offset += count
            if partial[channel]?.count == 32_000 {
                guard (queues[channel]?.count ?? 0) < 2 else { reject(.overflow); return }
                queues[channel,default:[]].append(partial[channel]!)
                partial[channel] = nil
            }
        }
    }
    func fail() {
        lock.lock()
        guard !closed, error == nil else { lock.unlock(); return }
        reject(.interrupted); let notify = !notified; notified = true
        lock.unlock(); if notify { onFailure?() }
    }
    func take(_ channel: PreviewAudioChannel) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        if let error { throw error }
        guard !closed else { throw CancellationError() }
        guard queues[channel]?.isEmpty == false else { return nil }
        return queues[channel]!.removeFirst()
    }
    func takeIfReady() throws -> [PreviewAudioChannel:Data]? {
        lock.lock(); defer { lock.unlock() }
        if let error { throw error }
        guard !closed else { throw CancellationError() }
        guard PreviewAudioChannel.allCases.allSatisfy({ queues[$0]?.isEmpty == false }) else { return nil }
        return Dictionary(uniqueKeysWithValues: PreviewAudioChannel.allCases.map { ($0,queues[$0]!.removeFirst()) })
    }
    func clear() { lock.lock(); closed = true; queues = [:]; partial = [:]; lock.unlock() }
    var byteCount: Int {
        lock.lock(); defer { lock.unlock() }
        return queues.values.flatMap { $0 }.reduce(0) { $0 + $1.count } + partial.values.reduce(0) { $0 + $1.count }
    }
}
