import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Checks whether the streams in a playlist actually respond.
///
/// Aggregated IPTV playlists rot quickly, and a dead entry is indistinguishable
/// from a live one until you try to open it. Probing uses a ranged `GET` rather
/// than `HEAD` because streaming servers frequently reject the latter, and it
/// bounds the transfer so a live stream cannot keep the connection open.
public struct StreamProbe: Sendable {
    public enum Status: Sendable, Hashable {
        case ok(code: Int)
        case redirected(code: Int, location: String)
        case unavailable(code: Int)
        case failed(reason: String)
        case skipped(reason: String)

        public var isOK: Bool {
            if case .ok = self { return true }
            return false
        }
    }

    public struct Report: Sendable {
        public var item: PlaylistItem
        public var status: Status
        /// Time to first response, in seconds.
        public var latency: TimeInterval?

        public init(item: PlaylistItem, status: Status, latency: TimeInterval?) {
            self.item = item
            self.status = status
            self.latency = latency
        }
    }

    public var timeout: TimeInterval
    public var userAgent: String
    /// How many probes may be in flight at once.
    public var concurrency: Int

    public init(
        timeout: TimeInterval = 10,
        userAgent: String = PlaylistLoader.defaultUserAgent,
        concurrency: Int = 8
    ) {
        self.timeout = timeout
        self.userAgent = userAgent
        self.concurrency = max(1, concurrency)
    }

    /// Probes every item, returning reports in the original order.
    ///
    /// `progress` is called once per completed probe, on an unspecified task.
    public func probe(
        _ items: [PlaylistItem],
        progress: (@Sendable (Report) -> Void)? = nil
    ) async -> [Report] {
        guard !items.isEmpty else { return [] }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpMaximumConnectionsPerHost = concurrency
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var results = [Report?](repeating: nil, count: items.count)
        let limit = min(concurrency, items.count)

        await withTaskGroup(of: (Int, Report).self) { group in
            var next = 0
            for _ in 0..<limit {
                let index = next
                group.addTask {
                    let report = await self.probeOne(items[index], session: session)
                    return (index, report)
                }
                next += 1
            }

            while let (index, report) = await group.next() {
                results[index] = report
                progress?(report)
                if next < items.count {
                    let pending = next
                    group.addTask {
                        let report = await self.probeOne(items[pending], session: session)
                        return (pending, report)
                    }
                    next += 1
                }
            }
        }

        return zip(items, results).map { item, report in
            report ?? Report(item: item, status: .failed(reason: "probe did not run"), latency: nil)
        }
    }

    private func probeOne(_ item: PlaylistItem, session: URLSession) async -> Report {
        guard let scheme = item.url.scheme?.lowercased() else {
            return Report(item: item, status: .skipped(reason: "no URL scheme"), latency: nil)
        }
        guard scheme == "http" || scheme == "https" else {
            return Report(item: item, status: .skipped(reason: "\(scheme) is not probeable"), latency: nil)
        }

        var request = URLRequest(url: item.url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // Ask for the first two bytes so a live stream cannot run forever.
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        for (name, value) in item.httpHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let start = Date()
        do {
            let (_, response) = try await PlaylistLoader.perform(request, session: session)
            let latency = Date().timeIntervalSince(start)
            guard let http = response as? HTTPURLResponse else {
                return Report(item: item, status: .ok(code: 200), latency: latency)
            }
            switch http.statusCode {
            case 200...299:
                return Report(item: item, status: .ok(code: http.statusCode), latency: latency)
            case 300...399:
                let location = http.value(forHTTPHeaderField: "Location") ?? "unknown"
                return Report(
                    item: item,
                    status: .redirected(code: http.statusCode, location: location),
                    latency: latency
                )
            default:
                return Report(item: item, status: .unavailable(code: http.statusCode), latency: latency)
            }
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return Report(item: item, status: .failed(reason: reason), latency: nil)
        }
    }
}

extension StreamProbe.Status: CustomStringConvertible {
    public var description: String {
        switch self {
        case let .ok(code): return "ok (\(code))"
        case let .redirected(code, location): return "redirect \(code) → \(location)"
        case let .unavailable(code): return "dead (\(code))"
        case let .failed(reason): return "failed (\(reason))"
        case let .skipped(reason): return "skipped (\(reason))"
        }
    }
}
