# AGENTS.md

Guidance for coding agents working in this repository.

## Project

LocalAgent is a private, on-device iOS AI agent built with SwiftUI and Google's LiteRT-LM runtime. It runs Gemma 4 / Qwen3 `.litertlm` models locally and gives them web tools, persistent chat history, context compaction, and a research harness.

- Platform: iOS 17.0+ (iPhone and iPad), Swift 5 language mode.
- UI: SwiftUI, `@Observable` models, `@MainActor` state.
- Runtime dependency: `google-ai-edge/LiteRT-LM`, pinned to `0.21.0` in `project.yml`.
- Project generation: XcodeGen (`project.yml` is the source of truth; do not hand-edit generated `.xcodeproj` settings).

## Build and test

```sh
brew install xcodegen
xcodegen generate

# Simulator build (arm64 slice is required)
xcodebuild -project LocalAgent.xcodeproj -scheme LocalAgent \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -derivedDataPath build/DerivedData \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build

# Unit tests
xcodebuild test -project LocalAgent.xcodeproj -scheme LocalAgent \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
```

CI is `.github/workflows/ios.yml` (runs on `macos-26`): pushes to `main` build the unsigned device IPA and upload only that artifact, with Swift packages cached; simulator unit tests run on pull requests or via `workflow_dispatch` with `run_tests: true` to keep macOS runner minutes low. Keep the workflow green.

## Repository layout

```text
LocalAgent/
  App/
    LocalAgentApp.swift     App entry point
    AppModel.swift          Main app state, chat orchestration, compaction, edit/retry, diagnostics
    RootView.swift          Navigation stack (Chat root; Models/Settings pushed)
  Agent/
    AgentTools.swift        Opencode tool schemas/descriptions, ToolProtocol bridge, tool activity bus
    ResearchService.swift   Multi-round research engine: Settings diagnostic planner loop, search/fetch, ranking, extraction, cache
    WebTools.swift          Search providers (DuckDuckGo/Brave/Tavily), opencode webfetch behavior, URL/DNS safety
  Models/
    ModelCatalog.swift      Built-in model catalog, compatibility heuristics, formatting
    ChatModels.swift        Chat transcript/session models, ChatStore persistence
  Services/
    LLMEngine.swift         LiteRT-LM engine/conversation lifecycle, streaming, manual tool loop, planner diagnostics
    ModelManager.swift      Resumable downloads, Hugging Face link imports, bundle inspection
    ModelStorage.swift      Application Support/Caches paths, install/delete/resume data
    SettingsStore.swift     Persisted app + per-model settings, system prompts
    HuggingFaceImport.swift Hugging Face URL parsing/resolution
  Utilities/
    OpenCodeHTML.swift      Direct port of opencode HTML→Markdown converter and text extractor
    OpenCodeHTMLEntities.swift HTML5 entity table used by the converter
    ToolOutput.swift        Direct port of opencode tool-output head/tail truncation
    HTMLText.swift          Entity/tag helpers used by search result parsing
    MarkdownParser.swift    Markdown block parser
  Views/
    Chat/                   ChatView, MessageRow, HistoryView (left slide-over), ModelPickerSheet
    Models/                 ModelsView, ModelCardView, ModelSettingsView, HuggingFaceImportSheet
    Settings/               SettingsView (includes Agent settings + Research trace view)
    Components/             Markdown content rendering
  Theme/Theme.swift         Semantic colors, shared small views, model icons
LocalAgentTests/            XCTest unit tests (parser, tools/harness, persistence, settings, prompts)
```

## Key architecture rules

### Agent loop & research harness

The primary agent flow is a direct port of opencode v2.6.7's manual tool-calling harness, not automatic runtime tool calling:

1. `LLMEngine.streamTurn` creates a `Conversation` with `automaticToolCalling: false` and the tool schemas (`AgentToolbox.makeSpecs`: `websearch`, `webfetch`, `todowrite`) when the loaded model supports tool calling. It streams one model round, collects any `ToolCall`s, executes the step's calls in parallel through `AppOpenAPITool`, truncates each tool result/error with `ToolOutputTruncator` (2000 lines / 50 KiB head-tail preview with saved full output), appends `Content.toolResponse` messages with role `.tool`, and loops until the model finishes without tool calls. Like opencode's default agent there is no step cap, doom-loop heuristic, or per-turn call/fetch/character budget.
2. Tool outputs and errors use opencode's schemas and model-facing text: `websearch` returns `## [title](url)` sections (optional ISO-8601 `Published:` line and content) or `No search results found. Please try a different query.`; `webfetch` fetches up to 5 MiB with opencode's headers/UA and Cloudflare retry, 10 manual redirects, content-type checks, and `OpenCodeHTML` conversion (Markdown/Text/HTML); `todowrite` summarizes the full list like opencode. Tool payloads are plain text (no structured citation objects or `source_number` fields); `ToolActivity` still records clickable sources for the UI.
3. Reasoning-channel KV filtering stays enabled so old thoughts do not leak into later rounds or follow-ups. Cancellation propagates through tool execution and page fetching. URL/DNS safety (blocking localhost/private/link-local targets) is the LocalAgent platform adjustment on top of opencode's URL/redirect validation.
4. The main agent can call multiple tools across steps and answers only after inspecting results. There is no hidden keyword router or automatic pre-research in the primary turn path.
5. Context management: chat compaction in `AppModel` merges older turns into memory while keeping recent turns raw; context estimates include system prompt, replayed history, tool schemas, and tool results. `ResearchService` / `ResearchPlanner` remain for the Settings deep-research diagnostic and unit-test fixtures, not for normal agent turns.
6. System prompt (`SettingsStore.defaultAgentPrompt`) is opencode's base `system.txt` prompt with its date instruction (`Today's date: <Date.toDateString()>`) appended. Custom user instructions are appended without replacing these core rules.

When changing agent/research behavior, preserve:
- opencode v2.6.7 tool descriptions, input schemas, text output formatting, and error strings,
- manual tool-call loop semantics (`automaticToolCalling: false`, `.toolResponse` role `.tool`, parallel same-step tools, no invented budgets),
- `OpenCodeHTML` converter behavior and `ToolOutputTruncator` limits,
- live `ToolActivity` streaming and persisted UI sources,
- URL safety and redirect validation,
- tests in `OpenCodeHTMLTests.swift`, `ToolOutputTests.swift`, `AgentHarnessTests.swift`, `ResearchServiceTests.swift`, `SearchTests.swift`, `WebToolsTests.swift`, and `TextProcessingTests.swift`.

### Models and engine

- `LLMEngine` owns `Engine`, active `Conversation`, configuration keys, load fallback (GPU → GPU without speculative → CPU), streaming token coalescing, manual tool-call loop, and cancellation. All UI state is `@MainActor @Observable`.
- The main `Conversation` uses `automaticToolCalling: false` so `LLMEngine` drives the opencode-style tool loop manually. Tools conform to `ToolProtocol` via `AppOpenAPITool` and return opencode-compatible plain text content.
- `ResearchService` temporary model calls (legacy diagnostic/planner/verifier helpers) use separate short-lived `Conversation`s; never mutate the active chat conversation for these calls.
- Gemma 4 bundles are GPU-only (`*-gpu.litertlm`); Simulator and CPU mode cannot load them. Do not remove advisories or block users based on RAM—heuristics are advisory only.
- Context is dynamic up to bundle/catalog max (Gemma 4 catalog max 128K, default 16K/8K). Live estimates scale with active context; tool outputs use opencode's fixed 2000-line / 50 KiB truncation.

### Persistence / settings

- `ChatStore` persists chats to Application Support JSON with ISO-8601 dates. New optional fields on `ChatSession`/`ChatMessage` must remain backward-compatible with older files (optional/defaulted decoding).
- Every model has isolated `PerModelSettings` (context, backend, speculative decoding, thinking, output budget, sampling). Changing or resetting one model must not affect others.
- `SettingsStore` has versioned migrations for legacy global settings and Gemma sampling defaults. Keep migration behavior tested.
- Downloads and model cache files are excluded from backup; imported models live under `Models/Imported`; catalog downloads under `Models/<modelID>`.
- Model downloads use a background `URLSession` (`ModelDownloadSession.identifier`) with `LocalAgentAppDelegate` bridging `handleEventsForBackgroundURLSession` completion handlers. Keep task descriptions, resume data, adopted background tasks, and imported-model placeholders compatible with background relaunches.

### Chat UI / live state

- Chat auto-follow uses `ScrollInteractionObserver` (UIScrollView pan + geometry observation) rather than `.defaultScrollAnchor(.bottom)` or SwiftUI drag gestures; do not reintroduce automatic bottom snapping while the user scrolls during streaming.
- Tool activities render opencode-style tool-call cards: tool name, input, full output, status/error, and clickable source links. Legacy deep-research trace events still render if present.
- Markdown supports GFM tables (`MarkdownParser` `.table` blocks with column alignment) rendered as horizontally scrollable `Grid` tables with inline Markdown in cells; preserve header/delimiter/body parsing and streaming (incomplete table stays a paragraph).
- Live metrics above the composer come from `LLMEngine` `.metrics` events (tok/s, context, TTFT), `ProcessMetrics.memoryFootprintBytes()` (RAM), and `AppModel`'s activity flags.

### Security / privacy

- Never send chats/prompts to a server. Only explicit search queries and page fetches leave the device.
- `URLSafety` blocks localhost/private/link-local/non-http(s) targets. `PageFetcher` validates redirect hops with `SafeRedirectDelegate`.
- Treat fetched page content as untrusted data: sanitize model control tokens in tool payloads (`AgentToolPayload.sanitize`). Search snippets and page text originate from fetched web content.
- Never commit `GITHUB_PAT` or any token/credential. It is an untracked local secret file; do not add it to git, commit messages, fixtures, or logs.

## Coding conventions

- Match surrounding style: 4-space indent, concise doc comments, no new external dependencies unless clearly necessary.
- Keep pure logic testable (static/helper functions) and put UI/runtime glue in `@MainActor` models.
- Avoid force unwraps in production code; use `guard`/fallbacks.
- Use existing helpers (`String.trimmed`, `truncated(to:)`, `HTMLText`, `ModelFormat`, `Theme`, `TopBarIconButton`, `DrawerToolbarButton`).
- Preserve existing user changes; do not overwrite unrelated work.
- Update tests for every behavior change and keep existing tests passing. Unit tests must not require live network access (use `URLProtocol` mocks / injected `ResearchService` closures).

## Useful test commands

```sh
# Run only relevant test classes after changing harness/research code
xcodebuild test -project LocalAgent.xcodeproj -scheme LocalAgent \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -only-testing:LocalAgentTests/ResearchServiceTests \
  -only-testing:LocalAgentTests/AgentHarnessTests \
  -only-testing:LocalAgentTests/SearchTests \
  -only-testing:LocalAgentTests/OpenCodeHTMLTests \
  -only-testing:LocalAgentTests/ToolOutputTests \
  -only-testing:LocalAgentTests/WebToolsTests \
  -only-testing:LocalAgentTests/TextProcessingTests \
  -only-testing:LocalAgentTests/StateTests \
  CODE_SIGNING_ALLOWED=NO
```

## Git / workflow

- `project.yml` uses `MARKETING_VERSION` / build number; bump only when asked.
- When asked to push, use the local `GITHUB_PAT` file without printing or staging it, and verify the GitHub Actions workflow completes.
- If CI fails on a test/build, inspect the job log, fix the cause, re-run tests, and push the fix.
- When a user says not to push, commit locally only.
