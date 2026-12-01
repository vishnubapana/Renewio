import Foundation

struct ScanRequestBody: Encodable {
    var ipaSha256: String
    var githubOwner: String
    var githubRepo: String
    var releaseTag: String
    var sourceCommit: String?
    var assetId: String?
    var assetName: String?
    var publishedAt: String?
    var policyVersion: String

    enum CodingKeys: String, CodingKey {
        case ipaSha256 = "ipa_sha256"
        case githubOwner = "github_owner"
        case githubRepo = "github_repo"
        case releaseTag = "release_tag"
        case sourceCommit = "source_commit"
        case assetId = "asset_id"
        case assetName = "asset_name"
        case publishedAt = "published_at"
        case policyVersion = "policy_version"
    }
}

struct ScanRequestResponse: Decodable {
    var jobId: String?
    var status: String?
    var scanStatus: String?
    var assessmentStatus: String?
    var reportId: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case jobId = "job_id"
        case status
        case scanStatus = "scan_status"
        case assessmentStatus = "assessment_status"
        case reportId = "report_id"
        case error
    }
}

enum SecurityClientError: LocalizedError {
    case notConfigured
    case notSignedIn
    case http(Int, String)
    case decoding
    case scanFailed(String)
    case hashMismatch

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Security backend is not configured. Set RenewioSupabaseURL and RenewioSupabaseAnonKey."
        case .notSignedIn:
            return "Could not start a security session. Check network and that Anonymous sign-ins are enabled in Supabase Auth."
        case let .http(code, body):
            return "Security API error (\(code)): \(body)"
        case .decoding:
            return "Could not parse security API response."
        case let .scanFailed(msg):
            return msg
        case .hashMismatch:
            return "IPA hash no longer matches the assessed artifact. Refusing to install."
        }
    }
}

/// How to recover after a 401 from Edge Functions without minting a new anonymous user when possible.
enum SessionRecoveryAction: Equatable {
    case refresh(String)
    case anonymousSignIn
}

@MainActor
final class SecurityClient: ObservableObject {
    @Published private(set) var accessToken: String?
    @Published private(set) var isReady = false

    private var refreshToken: String?
    private let session: URLSession = .shared
    private var ensureTask: Task<Void, Error>?

    init() {
        accessToken = KeychainStore.readSecurityAccessToken()
        refreshToken = KeychainStore.readSecurityRefreshToken()
        // Drop legacy email-password display; silent anonymous owns the session.
        KeychainStore.deleteSecurityUserEmail()
    }

    var isSignedIn: Bool { accessToken != nil && !(accessToken?.isEmpty ?? true) }

    /// Ensures a usable JWT exists (restore, refresh, or silent anonymous sign-in).
    func ensureSession() async throws {
        if let existing = ensureTask {
            try await existing.value
            return
        }
        let task = Task { @MainActor in
            defer { ensureTask = nil }
            try await self.ensureSessionUnconstrained()
        }
        ensureTask = task
        try await task.value
    }

    private func ensureSessionUnconstrained() async throws {
        guard SecurityConfig.isConfigured else {
            isReady = false
            throw SecurityClientError.notConfigured
        }

        if isSignedIn {
            isReady = true
            return
        }

        if let refresh = refreshToken, !refresh.isEmpty {
            do {
                try await refreshSession(refreshToken: refresh)
                isReady = true
                return
            } catch {
                clearSession()
            }
        }

        try await signInAnonymously()
        isReady = true
    }

    private func signInAnonymously() async throws {
        guard let base = SecurityConfig.supabaseURL else { throw SecurityClientError.notConfigured }
        let url = base.appendingPathComponent("auth/v1/signup")
        let json = try await postAuthJSON(url: url, body: ["data": [String: Any]()])
        try applyAuthJSON(json, fallbackError: "Anonymous sign-in failed. Enable Anonymous under Supabase Auth → Providers.")
    }

    private func refreshSession(refreshToken: String) async throws {
        guard let base = SecurityConfig.supabaseURL else { throw SecurityClientError.notConfigured }
        var components = URLComponents(url: base.appendingPathComponent("auth/v1/token"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "grant_type", value: "refresh_token")]
        guard let url = components?.url else { throw SecurityClientError.notConfigured }
        let json = try await postAuthJSON(url: url, body: ["refresh_token": refreshToken])
        try applyAuthJSON(json, fallbackError: "Session refresh failed.")
    }

    private func postAuthJSON(url: URL, body: [String: Any]) async throws -> [String: Any] {
        guard let anon = SecurityConfig.supabaseAnonKey else {
            throw SecurityClientError.notConfigured
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(anon, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(anon)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SecurityClientError.http(
                (resp as? HTTPURLResponse)?.statusCode ?? 0,
                Self.authErrorMessage(from: data, fallback: "Authentication failed.")
            )
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SecurityClientError.decoding
        }
        return json
    }

    private func applyAuthJSON(_ json: [String: Any], fallbackError: String) throws {
        guard let access = json["access_token"] as? String, !access.isEmpty else {
            throw SecurityClientError.scanFailed(fallbackError)
        }
        let refresh = json["refresh_token"] as? String
        applySession(accessToken: access, refreshToken: refresh)
    }

    private func applySession(accessToken: String, refreshToken: String?) {
        self.accessToken = accessToken
        KeychainStore.saveSecurityAccessToken(accessToken)
        if let refreshToken, !refreshToken.isEmpty {
            self.refreshToken = refreshToken
            KeychainStore.saveSecurityRefreshToken(refreshToken)
        }
        KeychainStore.deleteSecurityUserEmail()
    }

    private func clearSession() {
        accessToken = nil
        refreshToken = nil
        isReady = false
        KeychainStore.clearSecuritySession()
    }

    /// On 401: drop the access token only, then refresh. Mint a new anonymous user only if refresh fails.
    private func recoverSessionAfterUnauthorized() async throws {
        accessToken = nil
        KeychainStore.deleteSecurityAccessToken()
        isReady = false

        switch Self.sessionRecoveryAction(refreshToken: refreshToken) {
        case let .refresh(token):
            do {
                try await refreshSession(refreshToken: token)
                isReady = true
                return
            } catch {
                clearSession()
            }
        case .anonymousSignIn:
            clearSession()
        }

        try await signInAnonymously()
        isReady = true
    }

    /// Prefer refresh over anonymous re-signup so the Mac keeps the same user_id / approvals.
    nonisolated static func sessionRecoveryAction(refreshToken: String?) -> SessionRecoveryAction {
        if let refreshToken, !refreshToken.isEmpty {
            return .refresh(refreshToken)
        }
        return .anonymousSignIn
    }

    /// Prefer GoTrue `msg` / `error_description`.
    nonisolated static func authErrorMessage(from data: Data, fallback: String) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? fallback : raw
        }
        let code = (json["error_code"] as? String) ?? ""
        let msg = (json["msg"] as? String)
            ?? (json["error_description"] as? String)
            ?? (json["message"] as? String)
            ?? fallback
        if code == "anonymous_provider_disabled" {
            return "Anonymous sign-ins are disabled. Enable Anonymous under Supabase Auth → Providers."
        }
        return msg
    }

    func requestScan(_ body: ScanRequestBody) async throws -> ScanRequestResponse {
        try await postFunction(name: "request-scan", body: body, as: ScanRequestResponse.self)
    }

    func checkEligibility(
        ipaSha256: String,
        isAutoRenew: Bool,
        localReportSha256: String? = nil,
        localAssessmentStatus: String? = nil,
        localCheckedAt: Date? = nil
    ) async throws -> EligibilityResult {
        var payload: [String: Any] = [
            "ipa_sha256": ipaSha256,
            "policy_version": SecurityConfig.policyVersion,
            "is_auto_renew": isAutoRenew,
            "offline_grace_hours": OfflineRenewPolicy.graceHours,
        ]
        if let localReportSha256 { payload["local_report_sha256"] = localReportSha256 }
        if let localAssessmentStatus { payload["local_assessment_status"] = localAssessmentStatus }
        if let localCheckedAt {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            payload["local_checked_at"] = f.string(from: localCheckedAt)
        }
        let data = try await postFunctionRaw(name: "check-eligibility", jsonObject: payload)
        return try Self.parseEligibility(data, fallbackSha: ipaSha256)
    }

    func recordApproval(ipaSha256: String, reportID: String, findingIDs: [String]) async throws {
        struct Body: Encodable {
            var ipa_sha256: String
            var report_id: String
            var finding_ids: [String]
        }
        struct Resp: Decodable { var ok: Bool? }
        _ = try await postFunction(
            name: "record-approval",
            body: Body(ipa_sha256: ipaSha256, report_id: reportID, finding_ids: findingIDs),
            as: Resp.self
        )
    }

    func pollUntilComplete(
        jobID: String?,
        ipaSha256: String,
        timeout: TimeInterval = 900,
        pollInterval: TimeInterval = 5
    ) async throws -> EligibilityResult {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let result = try await checkEligibility(ipaSha256: ipaSha256, isAutoRenew: false)
            switch result.installEligibility {
            case .pending:
                try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                continue
            case .allow, .allowWithApproval, .deny:
                if result.scanStatus == .queued || result.scanStatus == .scanning {
                    try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                    continue
                }
                return result
            }
        }
        throw SecurityClientError.scanFailed("Security scan timed out. Try again later.")
    }

    // MARK: - HTTP

    private func postFunction<T: Decodable, B: Encodable>(name: String, body: B, as: T.Type) async throws -> T {
        let data = try await postFunctionRaw(name: name, encodable: body)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SecurityClientError.decoding
        }
    }

    private func postFunctionRaw(name: String, encodable: some Encodable) async throws -> Data {
        let data = try JSONEncoder().encode(encodable)
        return try await postFunctionRaw(name: name, bodyData: data)
    }

    private func postFunctionRaw(name: String, jsonObject: [String: Any]) async throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: jsonObject)
        return try await postFunctionRaw(name: name, bodyData: data)
    }

    private func postFunctionRaw(name: String, bodyData: Data) async throws -> Data {
        try await ensureSession()
        return try await performFunctionRequest(name: name, bodyData: bodyData, allowRetry: true)
    }

    private func performFunctionRequest(name: String, bodyData: Data, allowRetry: Bool) async throws -> Data {
        guard let base = SecurityConfig.supabaseURL, let anon = SecurityConfig.supabaseAnonKey else {
            throw SecurityClientError.notConfigured
        }
        guard let token = accessToken, !token.isEmpty else {
            throw SecurityClientError.notSignedIn
        }
        let url = base.appendingPathComponent("functions/v1/\(name)")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(anon, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = bodyData
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw SecurityClientError.http(0, "") }
        if http.statusCode == 401, allowRetry {
            try await recoverSessionAfterUnauthorized()
            return try await performFunctionRequest(name: name, bodyData: bodyData, allowRetry: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SecurityClientError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private static func parseEligibility(_ data: Data, fallbackSha: String) throws -> EligibilityResult {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SecurityClientError.decoding
        }
        let scanRaw = json["scan_status"] as? String ?? "not_scanned"
        let assessRaw = json["assessment_status"] as? String
        let eligRaw = json["install_eligibility"] as? String ?? "deny"
        var findings: [RemoteFinding] = []
        if let arr = json["findings"] as? [[String: Any]] {
            for item in arr {
                findings.append(
                    RemoteFinding(
                        id: item["id"] as? String ?? UUID().uuidString,
                        scanner: item["scanner"] as? String ?? "",
                        severity: item["severity"] as? String ?? "unknown",
                        title: item["title"] as? String ?? "",
                        summary: item["summary"] as? String,
                        overrideEligible: item["override_eligible"] as? Bool ?? true
                    )
                )
            }
        }
        let approval = json["user_approval"] as? [String: Any]
        return EligibilityResult(
            scanStatus: ScanStatus(rawValue: scanRaw) ?? .notScanned,
            assessmentStatus: assessRaw.flatMap(AssessmentStatus.init(rawValue:)),
            installEligibility: InstallEligibility(rawValue: eligRaw) ?? .deny,
            reportID: json["report_id"] as? String,
            reportSha256: json["report_sha256"] as? String,
            ipaSha256: (json["ipa_sha256"] as? String) ?? fallbackSha,
            limitations: json["limitations"] as? [String] ?? [],
            findingsSummary: json["findings_summary"] as? [String: Int] ?? [:],
            findings: findings,
            reasons: json["reasons"] as? [String] ?? [],
            reportJSON: json["report"] as? [String: Any],
            userApprovalState: approval?["state"] as? String,
            offlineGrace: json["offline_grace"] as? Bool ?? false
        )
    }
}
