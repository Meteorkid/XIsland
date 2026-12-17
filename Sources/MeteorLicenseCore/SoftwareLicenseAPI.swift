import Foundation

public struct SoftwareLicenseResponse: Codable, Sendable {
    public let lease: String
    public let deviceToken: String
}

public protocol SoftwareLicenseTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionLicenseTransport: SoftwareLicenseTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw SoftwareLicenseError.network("Invalid HTTP response")
        }
        return (data, response)
    }
}

public struct SoftwareLicenseAPI {
    private let baseURL: URL
    private let transport: any SoftwareLicenseTransport

    public init(baseURL: URL, transport: any SoftwareLicenseTransport = URLSessionLicenseTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func trial(productId: String, deviceId: String, deviceName: String) async throws -> SoftwareLicenseResponse {
        try await leaseRequest("trial", body: ["productId": productId, "deviceId": deviceId, "deviceName": String(deviceName.prefix(100))])
    }

    public func activate(productId: String, deviceId: String, deviceName: String, code: String) async throws -> SoftwareLicenseResponse {
        try await leaseRequest("activate", body: ["productId": productId, "deviceId": deviceId, "deviceName": String(deviceName.prefix(100)), "code": code])
    }

    public func refresh(productId: String, deviceId: String, deviceName: String, deviceToken: String) async throws -> SoftwareLicenseResponse {
        try await leaseRequest("refresh", body: ["productId": productId, "deviceId": deviceId, "deviceName": String(deviceName.prefix(100)), "deviceToken": deviceToken])
    }

    public func deactivate(productId: String, deviceId: String, deviceName: String, deviceToken: String) async throws {
        _ = try await request("deactivate", body: ["productId": productId, "deviceId": deviceId, "deviceName": String(deviceName.prefix(100)), "deviceToken": deviceToken])
    }

    private func leaseRequest(_ action: String, body: [String: String]) async throws -> SoftwareLicenseResponse {
        let data = try await request(action, body: body)
        guard let response = try? JSONDecoder().decode(SoftwareLicenseResponse.self, from: data),
              !response.deviceToken.isEmpty, response.deviceToken.count <= 4096 else {
            throw SoftwareLicenseError.invalidLease
        }
        return response
    }

    private func request(_ action: String, body: [String: String]) async throws -> Data {
        guard baseURL.scheme == "https", baseURL.user == nil, baseURL.password == nil else {
            throw SoftwareLicenseError.unconfigured
        }
        let url = baseURL.appendingPathComponent("api/software-licenses/\(action)")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        let data: Data
        let response: HTTPURLResponse
        do { (data, response) = try await transport.send(request) }
        catch let error as SoftwareLicenseError { throw error }
        catch { throw SoftwareLicenseError.network(error.localizedDescription) }
        try Task.checkCancellation()
        guard data.count <= 65_536 else { throw SoftwareLicenseError.invalidLease }
        guard (200...299).contains(response.statusCode) else {
            struct Failure: Decodable { var code: String?; var error: String?; var message: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            let code = failure?.code ?? "request_failed"
            throw SoftwareLicenseError.server(status: response.statusCode, code: code,
                message: Self.chineseMessage(code: code, serverMessage: failure?.message ?? failure?.error))
        }
        return data
    }

    /// 服务端 message 可能是英文；已知业务码统一映射为中文提示，
    /// 服务端已给出中文时保留原文，未知英文不直接抛给用户。
    static func chineseMessage(code: String, serverMessage: String?) -> String {
        switch code {
        case "invalid_code", "code_not_found", "license_not_found":
            return "激活码无效，请核对后重试。"
        case "device_limit_exceeded", "too_many_devices", "device_limit":
            return "该激活码已绑定 3 台设备，请先在其他设备解绑后再试。"
        case "trial_used", "invalid_trial", "trial_expired":
            return "本机试用已结束，请输入激活码继续使用。"
        case "expired", "license_expired":
            return "授权已到期，请输入新的激活码或续费。"
        case "device_revoked", "revoked", "license_revoked":
            return "授权已撤销，请重新激活或联系管理员。"
        case "product_mismatch":
            return "该激活码不适用于 XIsland，请核对产品后重试。"
        default:
            if let serverMessage, serverMessage.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
                return String(serverMessage.prefix(300))
            }
            return "授权服务暂时不可用，请稍后重试。"
        }
    }
}
