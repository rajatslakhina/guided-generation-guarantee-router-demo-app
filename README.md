# GuaranteeRouter Demo

**What happens in an iOS app when Claude answers "HTTP 200" but the JSON doesn't match your schema?** This SwiftUI app routes one trip-summary request through [GuaranteeRouter](https://github.com/rajatslakhina/guided-generation-guarantee-router) in seven scripted scenarios, and shows the typed outcome, every attempt, the tokens each one reported, and what was wasted.

<img src="Demo/Screenshots/schemaMissrepeat.png" width="320" alt="Schema miss scenario: REPAIRED from claude-sonnet-5-6 with relaxedSchema; Lisbon long weekend, 3 nights, budget unknown; attempt 1 strict schema miss, 434 tokens reported, attempt 2 relaxed usable, 466 tokens reported; telemetry for 2 requests shows 4 attempts, 2 schema misses (50%), 868 wasted tokens, about $0.0029">

*The schema-miss scenario, routed twice: the strict attempt comes back as `schema_enforcement_failed` with cut-off JSON, the relaxed retry returns a `null` budget, and the app shows "budget unknown" instead of a made-up number.*

## Why this matters

On 21 December 2026 Anthropic's changelog said Claude Opus 5.6 and Sonnet 5.6 use Structured Outputs v2 and "the API no longer guarantees that a response matches your schema." In what Anthropic's docs call rare cases, the Claude API answers HTTP 200 with `stop_reason: "schema_enforcement_failed"` and bills the response; on Amazon Bedrock the request, for now, returns a 400 error (or, on a stream, ends with an error) ([Troubleshooting structured outputs](https://platform.claude.com/docs/en/build-with-claude/structured-outputs/troubleshooting#schema-enforcement-failed), [changelog](https://claude.com/changelog/structured-outputs-v2)). Apple, by contrast, describes guided generation on its on-device model as giving "strong guarantees that the response is in a format you expect" ([Apple docs](https://developer.apple.com/documentation/foundationmodels/generating-swift-data-structures-with-guided-generation)). An app that puts both behind one protocol needs one written-down policy for what to do when the promise breaks. The library README explains the design; this app lets you watch it.

## The seven scenarios

| Scenario | What the scripted provider does | What the router does |
|---|---|---|
| Clean | Claude returns JSON matching the strict schema | `VALID` |
| Schema miss | Claude: HTTP 200, `schema_enforcement_failed`, cut-off JSON (the rare case the docs describe) | Asks Claude again with the relaxed schema: `REPAIRED`, budget unknown |
| Bedrock 400 | Bedrock returns HTTP 400 (the sample reports no usage for it) | Same schema miss; moves to the on-device model: `VALID` |
| Code fence | A provider only prompted for JSON (no enforced output) wraps good JSON in a Markdown code fence | Strips the fence: `REPAIRED` (`strippedCodeFence`) |
| Wrong value | Claude returns schema-valid JSON with 0 nights | Domain check rejects it; the on-device model answers: `VALID` |
| Privacy | (never called) | The feature keeps prompts on the device (the default policy), so Claude is skipped before any call: `VALID` from on-device |
| Budget | Claude's schema miss (434 tokens reported) is charged its 1,444-token reservation against a 2,500-token budget | The next attempt's 1,444-token reservation does not fit the 1,056 tokens left: `FALLBACK` to the manual form |

<p>
<img src="Demo/Screenshots/bedrock400.png" width="200" alt="Bedrock 400 scenario: VALID from on-device after bedrock-claude's schema miss, 0 tokens reported">
<img src="Demo/Screenshots/invariant.png" width="200" alt="Wrong value scenario: VALID from on-device after claude-sonnet-5-6 returned nights < 1">
<img src="Demo/Screenshots/privacy.png" width="200" alt="Privacy scenario: VALID from on-device; claude-sonnet-5-6 skipped because thirdPartyCloud is not allowed">
<img src="Demo/Screenshots/budget.png" width="200" alt="Budget scenario: FALLBACK to the manual form, budget too small for the next attempt; bedrock-claude skipped, needs 1,444 tokens, 1,056 tokens left">
</p>

All eight captures (seven scenarios plus the schema-miss scenario routed twice) are in [`Demo/Screenshots`](Demo/Screenshots).

**Every provider response here is a hand-written sample** shaped like a case the docs describe. The app makes no network call and calls no real model, including Apple's: the "on-device" provider is scripted too. What is real is the routing: the library code that decides, records and reports.

## How to run it

1. `git clone https://github.com/rajatslakhina/guided-generation-guarantee-router-demo-app.git`
2. Open `Demo.xcodeproj` in Xcode 16.4 or later. Xcode resolves GuaranteeRouter from GitHub: the project requires it from 1.0.0 up to the next major version, and the committed `Package.resolved` pins v1.0.0.
3. Select the `Demo` scheme and an iPhone Simulator (iOS 17 or later), then Build & Run.
4. Pick a scenario from the menu and tap **Route request**. Telemetry accumulates for the life of the app.

To run every scenario headlessly and capture the screenshots yourself: `scripts/run-sim.sh . <output dir>` (creates a fresh simulator, launches the app once per scenario with `-scenario <name>`, waits for the app to write its summary, checks the process is still alive, captures a screenshot, and deletes the simulator). It defaults to an iPhone 17 Pro on iOS 27.3; for another Xcode, set `DEVICE_TYPE` and `RUNTIME` from `xcrun simctl list devicetypes` / `runtimes`. The script drives the app through launch arguments, which call the same `RouterModel.run()` that the **Route request** button calls (`-repeat` calls it a second time); it does not tap the picker or the button.

## How it is built

- `Demo/DemoApp.swift` is the whole app. It owns the value type (`TripSummary` with its invariants), both JSON Schemas, the provider manifests (sample token counts assume a system prompt, the JSON Schema and trip details, about 420 input tokens; illustrative prices of $3 / $15 per million input / output tokens for the two Claude providers and $1 / $4 for `prompt-only-json`, used only for the waste estimate), the scripted providers, and one `FeaturePolicy` per scenario. Those are the parts a real app writes; the library supplies the routing.
- The package is a remote Swift Package reference to the library's GitHub URL, required from 1.0.0 up to the next major version, with `Package.resolved` committed to pin v1.0.0.
- CI (`.github/workflows/ci.yml`) selects Xcode 16.4 on a `macos-15` runner, resolves the package from GitHub using only the committed `Package.resolved`, and builds for `generic/platform=iOS Simulator`. It does not launch a simulator.

## Verification

- **Simulator**: `scripts/run-sim.sh` built the app with Xcode 27.3 against GuaranteeRouter v1.0.0 resolved from GitHub (the committed `Package.resolved`, revision `b0b51cb`, which the v1.0.0 tag points at), then launched it once per scenario, plus a second route of the schema-miss scenario, on a fresh simulator: 8 launches, each still running when its screenshot was taken. The eight screenshots in `Demo/Screenshots` are byte-identical to that run's captures (the run built demo commit `fc1ae35`; the screenshots were committed after it). The script drives launch arguments; it did not tap the picker or the button.
- **CI** on commit `20b34bd` ([run](https://github.com/rajatslakhina/guided-generation-guarantee-router-demo-app/actions/runs/51777394581)): resolves the package from GitHub using only the committed `Package.resolved`, builds for `generic/platform=iOS Simulator` with Xcode 16.4, and checks that the pin was not rewritten and that the tag points at the resolved revision. It does not launch a simulator.
  - Resolve the pinned package from GitHub and build for iOS Simulator: success
- **Not run**: no real model; every provider response is a hand-written sample.

## License

MIT. See [LICENSE](LICENSE).
