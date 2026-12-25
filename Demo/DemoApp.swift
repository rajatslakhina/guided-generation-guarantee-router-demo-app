import Foundation
import GuaranteeRouter
import SwiftUI

// MARK: - The value the app asks a model for

/// A trip summary. `budgetUSD` is required in both schemas, an integer in the strict one and an
/// integer or `null` in the relaxed one, so a model that cannot know it says "unknown" instead
/// of inventing a number.
struct TripSummary: GuidedValue, Equatable {
    var title: String
    var nights: Int
    var budgetUSD: Int?

    func invariantViolations() -> [String] {
        var broken: [String] = []
        if title.isEmpty { broken.append("title is empty") }
        if nights < 1 { broken.append("nights < 1") }
        if let budgetUSD, budgetUSD < 0 { broken.append("budget < 0") }
        return broken
    }

    /// The app's path without AI: an empty form the person fills in.
    static let manualEntry = TripSummary(title: "Enter your trip", nights: 1, budgetUSD: nil)
}

let tripSchema = GuidedSchema(
    name: "TripSummary",
    strict: #"{"type":"object","required":["title","nights","budgetUSD"],"properties":{"title":{"type":"string"},"nights":{"type":"integer"},"budgetUSD":{"type":"integer"}}}"#,
    relaxed: #"{"type":"object","required":["title","nights","budgetUSD"],"properties":{"title":{"type":"string"},"nights":{"type":"integer"},"budgetUSD":{"type":["integer","null"]}}}"#)

// MARK: - Scripted providers (hand-written sample responses, no network)
// Prices are illustrative ($3 / $15 per million input / output tokens for the two Claude
// providers, $1 / $4 for prompt-only-json), used only for the waste estimate.

/// The demo's providers. Every response is a hand-written sample shaped like a case Claude's and
/// Apple's docs describe; nothing here calls a real model.
enum DemoProviders {
    static let onDevice = ProviderManifest(
        id: "on-device", schemaGuarantee: .enforced, privacy: .onDevice,
        contextTokens: 4_096, maxOutputTokens: 1_024)
    static let claude = ProviderManifest(
        id: "claude-sonnet-5-6", schemaGuarantee: .bestEffort, privacy: .thirdPartyCloud,
        contextTokens: 200_000, maxOutputTokens: 2_048,
        inputMicroUSDPerMillionTokens: 3_000_000, outputMicroUSDPerMillionTokens: 15_000_000)
    /// A provider used without enforced output (only prompted to answer in JSON).
    static let promptOnly = ProviderManifest(
        id: "prompt-only-json", schemaGuarantee: .bestEffort, privacy: .thirdPartyCloud,
        contextTokens: 32_000, maxOutputTokens: 1_024,
        inputMicroUSDPerMillionTokens: 1_000_000, outputMicroUSDPerMillionTokens: 4_000_000)
    static let bedrock = ProviderManifest(
        id: "bedrock-claude", schemaGuarantee: .bestEffort, privacy: .thirdPartyCloud,
        contextTokens: 200_000, maxOutputTokens: 2_048,
        inputMicroUSDPerMillionTokens: 3_000_000, outputMicroUSDPerMillionTokens: 15_000_000)
}

enum Reply: Sendable {
    case text(String, CompletionStopReason, input: Int64, output: Int64)
    case schema400(input: Int64)
}

/// Replays one reply per call; out of replies means `.unavailable`.
final class ScriptedProvider: GuidedProvider, @unchecked Sendable {
    let manifest: ProviderManifest
    private let lock = NSLock()
    private var replies: [Reply]

    init(_ manifest: ProviderManifest, _ replies: [Reply]) {
        self.manifest = manifest
        self.replies = replies
    }

    func generate(_ request: GuidedRequest) async throws -> ProviderResponse {
        let next: Reply? = lock.withLock { replies.isEmpty ? nil : replies.removeFirst() }
        try await Task.sleep(nanoseconds: 150_000_000)  // so the run is visible
        switch next {
        case nil:
            throw ProviderError.unavailable
        case let .schema400(input):
            throw ProviderError.responseDidNotMatchSchema(usage: TokenUsage(input: input, output: 0))
        case let .text(text, stop, input, output):
            return ProviderResponse(text: text, stopReason: stop, usage: TokenUsage(input: input, output: output))
        }
    }
}

// MARK: - Scenarios

enum Scenario: String, CaseIterable, Identifiable, Sendable {
    case clean, schemaMiss, bedrock400, fenced, invariant, privacy, budget

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clean: "Clean"
        case .schemaMiss: "Schema miss"
        case .bedrock400: "Bedrock 400"
        case .fenced: "Code fence"
        case .invariant: "Wrong value"
        case .privacy: "Privacy"
        case .budget: "Budget"
        }
    }

    var explanation: String {
        switch self {
        case .clean: "Claude returns JSON that matches the strict schema."
        case .schemaMiss: "In what Anthropic calls rare cases, Claude answers HTTP 200 with stop_reason schema_enforcement_failed and cut-off JSON. The router asks again with the relaxed schema; the budget comes back null, shown as unknown."
        case .bedrock400: "On Bedrock, a request that cannot match the schema returns HTTP 400 (for now, per Anthropic's changelog). Same schema miss to the router; it moves to the on-device model. The sample reports no usage for the 400."
        case .fenced: "A provider that is only prompted for JSON (no enforced output) wraps good JSON in a Markdown code fence. The router strips the fence and says so."
        case .invariant: "Claude returns JSON that matches the schema but has 0 nights. The domain check rejects it; the on-device model answers."
        case .privacy: "This feature keeps prompts on the device (the default policy), so Claude is skipped before any call."
        case .budget: "The feature allows 2,500 tokens. Claude's schema miss is charged its 1,444-token reservation (the 420-token input estimate plus the 1,024-token output cap), so the next attempt's 1,444-token reservation does not fit the 1,056 tokens left. The app shows its manual form."
        }
    }

    // Sample token counts assume a system prompt, the JSON Schema and the trip details on top of
    // the one-line request shown in the app: about 420 input tokens.
    private static let good = #"{"title":"Lisbon long weekend","nights":3,"budgetUSD":900}"#
    private static let cut = #"{"title":"Lisbon long weekend","nights":3,"budg"#

    func makeProviders() -> [any GuidedProvider] {
        let device = ScriptedProvider(DemoProviders.onDevice, [.text(Self.good, .endTurn, input: 420, output: 38)])
        switch self {
        case .clean:
            return [ScriptedProvider(DemoProviders.claude, [.text(Self.good, .endTurn, input: 420, output: 41)]), device]
        case .schemaMiss:
            return [ScriptedProvider(DemoProviders.claude, [
                .text(Self.cut, .schemaEnforcementFailed, input: 420, output: 14),
                .text(#"{"title":"Lisbon long weekend","nights":3,"budgetUSD":null}"#, .endTurn, input: 430, output: 36),
            ]), device]
        case .bedrock400:
            return [ScriptedProvider(DemoProviders.bedrock, [.schema400(input: 0)]), device]
        case .fenced:
            return [ScriptedProvider(DemoProviders.promptOnly, [.text("```json\n\(Self.good)\n```", .endTurn, input: 420, output: 47)]), device]
        case .invariant:
            return [ScriptedProvider(DemoProviders.claude, [.text(#"{"title":"Lisbon long weekend","nights":0,"budgetUSD":900}"#, .endTurn, input: 420, output: 40)]), device]
        case .privacy:
            return [ScriptedProvider(DemoProviders.claude, [.text(Self.good, .endTurn, input: 420, output: 41)]), device]
        case .budget:
            return [
                ScriptedProvider(DemoProviders.claude, [.text(Self.cut, .schemaEnforcementFailed, input: 420, output: 14)]),
                ScriptedProvider(DemoProviders.bedrock, [.text(Self.good, .endTurn, input: 420, output: 41)]),
            ]
        }
    }

    var policy: FeaturePolicy {
        let cloud: Set<PrivacyClass> = [.onDevice, .thirdPartyCloud]
        switch self {
        case .clean, .invariant:
            return FeaturePolicy(name: "trip-summary", providerOrder: ["claude-sonnet-5-6", "on-device"], allowedPrivacy: cloud)
        case .fenced:
            return FeaturePolicy(name: "trip-summary", providerOrder: ["prompt-only-json", "on-device"], allowedPrivacy: cloud)
        case .schemaMiss:
            return FeaturePolicy(name: "trip-summary", providerOrder: ["claude-sonnet-5-6", "on-device"],
                                 allowedPrivacy: cloud, allowsRelaxedRetry: true, maxAttempts: 3)
        case .bedrock400:
            return FeaturePolicy(name: "trip-summary", providerOrder: ["bedrock-claude", "on-device"], allowedPrivacy: cloud)
        case .privacy:
            return FeaturePolicy(name: "trip-summary", providerOrder: ["claude-sonnet-5-6", "on-device"])
        case .budget:
            return FeaturePolicy(name: "trip-summary", providerOrder: ["claude-sonnet-5-6", "bedrock-claude"],
                                 allowedPrivacy: cloud, maxAttempts: 3, tokenBudget: 2_500,
                                 maxOutputTokens: 1_024, estimatedInputTokens: 420)
        }
    }
}

// MARK: - View model

@MainActor
final class RouterModel: ObservableObject {
    @Published var scenario: Scenario = .schemaMiss
    @Published var running = false
    @Published var result: GuidedResult<TripSummary>?
    @Published var stats: [ProviderStats] = []
    @Published var routes: Int64 = 0
    @Published var errorText: String?
    let telemetry = GuidedTelemetry()

    func run() async {
        // A second tap before the button disables must not start a second, overlapping run.
        guard !running else { return }
        running = true
        errorText = nil
        defer { running = false }
        do {
            let router = try GuidedRouter(providers: scenario.makeProviders(), telemetry: telemetry)
            result = try await router.route(TripSummary.self, prompt: "Summarise my Lisbon trip: 3 nights.",
                                            schema: tripSchema, policy: scenario.policy,
                                            fallback: { TripSummary.manualEntry })
        } catch {
            result = nil
            errorText = String(describing: error)
        }
        stats = await telemetry.snapshot()
        routes = await telemetry.routeCount()
    }

    /// One line per fact, written to Documents/scenario-done.txt for the Simulator script.
    func summary() -> String {
        guard let result else { return "error: \(errorText ?? "none")" }
        var lines = ["scenario: \(scenario.rawValue)", "outcome: \(OutcomeText(result.outcome).label)"]
        if let value = result.outcome.value {
            lines.append("value: \(value.title), \(AttemptText.count(Int64(value.nights), "night")), budget \(value.budgetUSD.map { "$\($0)" } ?? "unknown")")
        }
        for attempt in result.report.attempts {
            lines.append("attempt: \(attempt.provider) \(attempt.mode.rawValue) \(AttemptText.describe(attempt.result)) reported=\(attempt.usage.total)")
        }
        for skip in result.report.skipped { lines.append("skipped: \(skip.provider) \(AttemptText.describe(skip.reason))") }
        lines.append("wasted tokens: \(result.report.wastedTokens)")
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Text

struct OutcomeText {
    let label: String
    let detail: String
    let color: Color

    init(_ outcome: GuidedOutcome<TripSummary>) {
        switch outcome {
        case let .valid(_, provider):
            self.init(label: "VALID", detail: "from \(provider)", color: .green)
        case let .repaired(_, provider, repairs):
            self.init(label: "REPAIRED", detail: "from \(provider) · \(repairs.map(\.rawValue).joined(separator: ", "))", color: .orange)
        case let .fallback(_, reason):
            self.init(label: "FALLBACK", detail: "manual form · \(AttemptText.describe(reason))", color: .blue)
        case let .failed(reason):
            self.init(label: "FAILED", detail: AttemptText.describe(reason), color: .red)
        }
    }

    private init(label: String, detail: String, color: Color) {
        self.label = label
        self.detail = detail
        self.color = color
    }
}

enum AttemptText {
    static func describe(_ result: AttemptResult) -> String {
        switch result {
        case let .usable(repairs): repairs.isEmpty ? "usable" : "usable after \(repairs.map(\.rawValue).joined(separator: ", "))"
        case .schemaMiss: "schema miss"
        case .truncated: "truncated"
        case .refused: "refused"
        case .undecodable: "undecodable"
        case let .invariantViolated(rules): "wrong value: \(rules.joined(separator: ", "))"
        case let .unexpectedStop(reason): "stopped: \(reason)"
        case let .providerFailed(error): "adapter error: \(error)"
        case .cancelled: "cancelled"
        }
    }

    static func describe(_ reason: SkipReason) -> String {
        switch reason {
        case .unknownProvider: "unknown provider"
        case .listedTwice: "listed twice"
        case let .privacyNotAllowed(privacy): "privacy: \(privacy.rawValue) not allowed"
        case .schemaNotEnforced: "schema not enforced"
        case let .overTokenBudget(reserved, remaining): "remaining budget too small: needs \(count(reserved, "token")), \(count(remaining, "token")) left"
        case let .relaxedRetryOverTokenBudget(reserved, remaining): "relaxed retry not made: needs \(count(reserved, "token")), \(count(remaining, "token")) left"
        case let .contextTooSmall(needed, available): "context: needs \(count(needed, "token")), has \(count(available, "token"))"
        }
    }

    static func describe(_ failure: GuidedFailure) -> String {
        switch failure {
        case .noEligibleProvider: "no eligible provider"
        case .attemptsExhausted: "attempt cap reached"
        case .tokenBudgetExhausted: "budget too small for the next attempt"
        case .latencyBudgetExhausted: "latency budget used up"
        case .allProvidersFailed: "every provider failed"
        }
    }

    /// "1 night", "3 nights", "1,444 tokens".
    static func count(_ value: Int64, _ singular: String, _ plural: String? = nil) -> String {
        let number = value.formatted(.number.grouping(.automatic))
        return "\(number) \(value == 1 ? singular : (plural ?? singular + "s"))"
    }

    static func dollars(_ micro: Int64) -> String {
        String(format: "$%.4f", Double(micro) / 1_000_000)
    }
}

// MARK: - Views

struct RouterView: View {
    @ObservedObject var model: RouterModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Scripted providers · hand-written sample responses · no network")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Scenario", selection: $model.scenario) {
                        ForEach(Scenario.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .disabled(model.running)
                    .accessibilityIdentifier("scenarioPicker")
                    Text(model.scenario.explanation).font(.callout)
                    Button {
                        Task { await model.run() }
                    } label: {
                        Label(model.running ? "Routing…" : "Route request", systemImage: "arrow.triangle.branch")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
                    if let result = model.result {
                        ResultCard(result: result)
                    } else if let errorText = model.errorText {
                        Text(errorText).foregroundStyle(.red)
                    }
                    if !model.stats.isEmpty {
                        TelemetryCard(stats: model.stats, routes: model.routes)
                    }
                }
                .padding()
            }
            .onChange(of: model.scenario) { _, _ in
                model.result = nil
                model.errorText = nil
            }
            .navigationTitle("GuaranteeRouter")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct ResultCard: View {
    let result: GuidedResult<TripSummary>

    var body: some View {
        let outcome = OutcomeText(result.outcome)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(outcome.label).font(.headline.monospaced()).foregroundStyle(outcome.color)
                Text(outcome.detail).font(.subheadline).foregroundStyle(.secondary)
            }
            if let trip = result.outcome.value {
                Text(trip.title).font(.title3.bold())
                Text("\(AttemptText.count(Int64(trip.nights), "night")) · budget \(trip.budgetUSD.map { "$\($0)" } ?? "unknown")")
            }
            Divider()
            ForEach(Array(result.report.attempts.enumerated()), id: \.offset) { index, attempt in
                HStack(alignment: .top) {
                    Image(systemName: attempt.result.isUsable ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(attempt.result.isUsable ? .green : .red)
                    VStack(alignment: .leading) {
                        Text("\(index + 1). \(attempt.provider.rawValue) · \(attempt.mode.rawValue)").font(.subheadline.bold())
                        Text("\(AttemptText.describe(attempt.result)) · \(AttemptText.count(attempt.usage.total, "token")) reported")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !result.report.skipped.isEmpty {
                Text("Calls not made").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(Array(result.report.skipped.enumerated()), id: \.offset) { _, skip in
                    HStack(alignment: .top) {
                        Image(systemName: "forward.circle").foregroundStyle(.secondary)
                        Text("\(skip.provider.rawValue): \(AttemptText.describe(skip.reason))").font(.caption)
                    }
                }
            }
            Text("Wasted this request: \(AttemptText.count(result.report.wastedTokens, "token"))").font(.caption.bold())
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct TelemetryCard: View {
    let stats: [ProviderStats]
    let routes: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Telemetry (this launch, \(AttemptText.count(routes, "request")))").font(.headline)
            ForEach(stats, id: \.provider) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.provider.rawValue).font(.subheadline.bold())
                    Text("\(AttemptText.count(entry.attempts, "attempt")) · \(AttemptText.count(entry.schemaMisses, "schema miss", "schema misses")) (\(entry.schemaMissPercent)%) · wasted \(AttemptText.count(entry.wastedTokens, "token")) ≈ \(AttemptText.dollars(entry.wastedMicroUSD))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - App

@main
struct DemoApp: App {
    @StateObject private var model = RouterModel()

    var body: some Scene {
        WindowGroup {
            RouterView(model: model)
                .task { await runFromLaunchArguments() }
        }
    }

    /// `-scenario <name>` picks a scenario and runs it once (twice with `-repeat`), then writes a summary to
    /// Documents/scenario-done.txt so scripts/run-sim.sh knows the screen is ready.
    @MainActor
    private func runFromLaunchArguments() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-scenario"), flag + 1 < arguments.count,
              let scenario = Scenario(rawValue: arguments[flag + 1]) else { return }
        model.scenario = scenario
        await model.run()
        // `-repeat`: route the same scenario again, as a second tap on Route request would, so the
        // telemetry card shows two requests.
        if arguments.contains("-repeat") { await model.run() }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        if let url = documents?.appendingPathComponent("scenario-done.txt") {
            try? model.summary().write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
