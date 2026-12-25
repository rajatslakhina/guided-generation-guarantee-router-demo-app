# GuaranteeRouter Demo

**What happens in an iOS app when Claude answers "HTTP 200" but the JSON doesn't match your schema?** This SwiftUI app routes one trip-summary request through [GuaranteeRouter](https://github.com/rajatslakhina/guided-generation-guarantee-router) in seven scripted scenarios, and shows the typed outcome, every attempt, what each one was billed, and what was wasted.

<img src="Demo/Screenshots/schemaMissrepeat.png" width="320" alt="Schema miss scenario: REPAIRED from claude-sonnet-5-6 with relaxedSchema; Lisbon long weekend, 3 nights, budget unknown; attempt 1 strict schema miss billed 434 tokens, attempt 2 relaxed usable billed 466 tokens; telemetry for 2 requests shows 4 attempts, 2 schema misses (50%), 868 wasted tokens, about $0.0029">

*The schema-miss scenario, routed twice: the strict attempt comes back as `schema_enforcement_failed` with cut-off JSON, the relaxed retry returns a `null` budget, and the app shows "budget unknown" instead of a made-up number.*

## Why this matters

Since 21 December 2026, Claude Opus 5.6 and Sonnet 5.6 no longer guarantee that structured output matches your schema: the Claude API answers HTTP 200 with `stop_reason: "schema_enforcement_failed"` and bills the response, and Amazon Bedrock answers HTTP 400 ([Claude docs](https://platform.claude.com/docs/en/build-with-claude/structured-outputs/output-that-never-matches)). Apple, by contrast, describes guided generation on its on-device model as giving "strong guarantees that the response is in a format you expect" ([Apple docs](https://developer.apple.com/documentation/foundationmodels/generating-swift-data-structures-with-guided-generation)). An app that puts both behind one protocol needs one written-down policy for what to do when the promise breaks. The library README explains the design; this app lets you watch it.

## The seven scenarios

| Scenario | What the scripted provider does | What the router does |
|---|---|---|
| Clean | Claude returns JSON matching the strict schema | `VALID` |
| Schema miss | Claude: HTTP 200, `schema_enforcement_failed`, cut-off JSON | Asks Claude again with the relaxed schema: `REPAIRED`, budget unknown |
| Bedrock 400 | Bedrock refuses with HTTP 400 | Same schema miss; moves to the on-device model: `VALID` |
| Code fence | Claude wraps good JSON in a Markdown code fence | Strips the fence: `REPAIRED` (`strippedCodeFence`) |
| Wrong value | Claude returns schema-valid JSON with 0 nights | Domain check rejects it; the on-device model answers: `VALID` |
| Privacy | (never called) | The feature keeps prompts on the device (the default policy), so Claude is skipped before any call: `VALID` from on-device |
| Budget | Claude's schema miss is billed 2,014 tokens | The next attempt's 1,444-token reservation no longer fits the 3,000-token budget: `FALLBACK` to the manual form |

<p>
<img src="Demo/Screenshots/bedrock400.png" width="200" alt="Bedrock 400 scenario: VALID from on-device after bedrock-claude's schema miss billed 420 tokens">
<img src="Demo/Screenshots/invariant.png" width="200" alt="Wrong value scenario: VALID from on-device after claude-sonnet-5-6 returned nights < 1">
<img src="Demo/Screenshots/privacy.png" width="200" alt="Privacy scenario: VALID from on-device; claude-sonnet-5-6 skipped because thirdPartyCloud is not allowed">
<img src="Demo/Screenshots/budget.png" width="200" alt="Budget scenario: FALLBACK to the manual form because the token budget was used up; bedrock-claude skipped, needs 1,444 tokens, 986 left">
</p>

All eight captures (seven scenarios plus the schema-miss scenario routed twice) are in [`Demo/Screenshots`](Demo/Screenshots).

**Every provider response here is a hand-written sample** shaped like a case the docs describe. The app makes no network call and calls no real model, including Apple's: the "on-device" provider is scripted too. What is real is the routing: the library code that decides, records and reports.

## How to run it

1. `git clone https://github.com/rajatslakhina/guided-generation-guarantee-router-demo-app.git`
2. Open `Demo.xcodeproj` in Xcode 16.4 or later. Xcode resolves GuaranteeRouter from GitHub at the version pinned in the project.
3. Select the `Demo` scheme and an iPhone Simulator (iOS 17 or later), then Build & Run.
4. Pick a scenario from the menu and tap **Route request**. Telemetry accumulates for the life of the app.

To run every scenario headlessly and capture the screenshots yourself: `scripts/run-sim.sh . <output dir>` (creates a fresh simulator, launches the app once per scenario with `-scenario <name>`, waits for the app to write its summary, checks the process is still alive, captures a screenshot, and deletes the simulator).

## How it is built

- `Demo/DemoApp.swift` is the whole app. It owns the value type (`TripSummary` with its invariants), both JSON Schemas, the provider manifests (prices are Claude Sonnet-style $3 / $15 per million tokens, used only for the waste estimate), the scripted providers, and one `FeaturePolicy` per scenario. Those are the parts a real app writes; the library supplies the routing.
- The package is a remote Swift Package reference to the library's GitHub URL, pinned to a release, with `Package.resolved` committed.
- CI (`.github/workflows/ci.yml`) selects Xcode 16.4 on a `macos-15` runner, resolves the package from GitHub using only the committed `Package.resolved`, and builds for `generic/platform=iOS Simulator`. It does not launch a simulator.

## Verification

__VERIFICATION__

## License

MIT. See [LICENSE](LICENSE).
