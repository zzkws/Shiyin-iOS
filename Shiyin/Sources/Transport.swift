import Foundation

/// Requests are built only from constants and bounded, verified identifiers.
enum Transport {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
#if DEBUG && targetEnvironment(simulator) && SHIYIN_DAY
        if ProcessInfo.processInfo.arguments.contains("-ShiyinTestingOffline") {
            config.protocolClasses = [OfflineTestProtocol.self]
        }
#endif
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForResource = 45
        return URLSession(configuration:config)
    }()

    static func get(_ url: String, body: Data? = nil, mime: String? = nil, accept: String? = nil,
                    timeout: Double = 15, max: Int = 65_536, allowDuplicate: Bool = false,
                    onMissing: (@Sendable (Data) async -> Void)? = nil) async throws -> Data {
        guard let address = URL(string:url), address.scheme == "https" else { throw VowError.format }
        var req = URLRequest(url: address,timeoutInterval:timeout)
        if let body { req.httpMethod = "POST"; req.httpBody = body }
        if let mime { req.setValue(mime,forHTTPHeaderField:"Content-Type") }
        if let accept { req.setValue(accept,forHTTPHeaderField:"Accept") }
        do {
            let (stream,response) = try await session.bytes(for:req)
            guard let response = response as? HTTPURLResponse else { throw VowError.network }
            switch response.statusCode {
            case 202 where allowDuplicate: return Data()
            case 200...299: break
            case 404:
                // A calendar can return a short advisory while its proof is
                // pending. It must never be interpreted as a successful response.
                if let onMissing, response.expectedContentLength <= 256 {
                    var advisory = Data()
                    for try await byte in stream {
                        guard advisory.count < 256 else { throw VowError.missing }
                        advisory.append(byte)
                    }
                    await onMissing(advisory)
                }
                throw VowError.missing
            case 402: throw VowError.free
            case 429: throw VowError.limit
            default: throw VowError.network
            }
            guard response.expectedContentLength <= Int64(max) else { throw VowError.format }
            var data = Data()
            for try await b in stream {
                guard data.count < max else { throw VowError.format }
                data.append(b)
            }
            return data
        } catch let e as VowError { throw e }
        catch is CancellationError { throw CancellationError() }
        catch { throw VowError.network }
    }
    static func text(_ address: String, max: Int = 256) async throws -> String {
        let data = try await get(address,max:max)
        guard let s = String(data:data,encoding:.utf8) else { throw VowError.format }
        return s.cleaned
    }
    static func json<T: Decodable>(_ address: String, _ type: T.Type, body: Data? = nil, mime: String? = nil,
                                   timeout: Double = 15, max: Int = 65_536) async throws -> T {
        let bytes = try await get(address,body:body,mime:mime,timeout:timeout,max:max)
        do { return try JSONDecoder().decode(type,from:bytes) }
        catch { throw VowError.network }
    }
}

