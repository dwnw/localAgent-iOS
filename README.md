# LocalAgent for iOS

[![iOS CI](https://github.com/dwnw/localAgent-iOS/actions/workflows/ios.yml/badge.svg)](https://github.com/dwnw/localAgent-iOS/actions/workflows/ios.yml)

A private, on-device AI agent for iPhone and iPad. LocalAgent runs small language models locally with Google's [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) runtime, gives them live web tools, and keeps long conversations going with a long context window and explicit memory compaction.

No account, no API proxy, no cloud inference. Only search queries and page requests leave the device when the agent uses a web tool.

## What it does

- **Local models, downloaded in-app** — Gemma 4 E2B, Gemma 4 E4B, Qwen3 0.6B and Qwen3 1.7B as public, ungated `.litertlm` bundles from `litert-community` on Hugging Face — plus GPU editions of Gemma 4 E2B and E4B with a 128K context window. You can also import any compatible `.litertlm` file from Files.
- **Real agent tools** — `web_search`, `fetch_url` and `current_datetime` are native LiteRT-LM tools. The model decides when to call them; LocalAgent executes them, streams the activity to the UI, and feeds results back to the model in a loop.
- **Web search out of the box** — keyless DuckDuckGo HTML search by default, plus optional Brave Search and Tavily API providers in Settings.
- **Readable page fetch** — downloads public pages, strips scripts/styles/navigation, extracts the main article text, and blocks localhost/private-network URLs.
- **Long context** — context window picker up to the bundle maximum. Standard Gemma 4 and Qwen3 mobile bundles support 32K tokens; the dedicated **Gemma 4 128K GPU editions** advertise up to 128K tokens and unlock 64K/128K choices when the runtime reports that limit. Start modest and raise it as needed. A live token meter shows how much of the KV cache is used.
- **Context compaction** — when a chat starts filling the window, LocalAgent can condense earlier turns into a structured memory note (chunked, with map-reduce merging) and continue in the same chat. The full transcript stays visible; the native context is rebuilt from the memory note.
- **Thinking mode** — exposes Gemma 4 / Qwen3 reasoning as a quiet, collapsible "Thought process" row above the answer, with a configurable thinking budget.
- **Chat-first, no bottom tab bar** — the chat is the root screen. A menu button in the top bar opens a **full-screen Chats page** with New chat, Models, Settings and your conversation history (never a small popup). Models and Settings are pushed on the navigation stack with a normal back button.
- **Minimal, native chat UI** — centered model switcher in the top bar, flat message stream with Markdown, subtle indigo user bubbles, collapsible tool steps and sources, follow-tail scrolling with a jump-to-latest button, and a compact composer. Sending dismisses the keyboard. Failed or interrupted responses get a **Try again** button, and the waiting indicator says **Loading model…** while weights are warming up. Token streams are coalesced to ~20 UI updates per second so long answers stay smooth.
- **Chat history** — every cold launch opens a fresh chat, and the untouched draft is never saved into history. Previous conversations live in the full-screen Chats page, with auto-titles, swipe-to-delete, a checkmark on the open chat, and safeguards while a response is running.
- **Per-model settings** — every model has its own context window, compute backend, MTP toggle, thinking mode, thinking budget, max response length, temperature, top P and top K. Tap a model row or its gear in Models to edit that model only; resetting or deleting one model never touches another. Global Settings only holds Agent (web search / system prompt), General (auto-load, theme, haptics), Data and About.
- **Your device, your call** — LocalAgent never blocks a model because of RAM heuristics. Low-memory or GPU-only bundles show a clear advisory, but you can still download and try any model. Each model links to its Hugging Face page, and any `.litertlm` file downloaded from Hugging Face can be imported from Files. The runtime picks GPU (Metal) with automatic CPU fallback, optionally uses MTP when supported, and unloads on memory pressure when idle.

## Models

| Model | Size | Context | Min RAM | Notes |
| --- | --- | --- | --- | --- |
| Gemma 4 E2B | 2.48 GB | 32K | 6 GB | Recommended. Best balance of agent quality and speed. CPU or GPU. |
| Gemma 4 E4B | 3.49 GB | 32K | 8 GB | Better reasoning; best on 12 GB devices. CPU or GPU. |
| Gemma 4 E2B 128K | 2.39 GB | 128K | 8 GB | GPU-only export with the full 128K window. Best on 12 GB+ devices. |
| Gemma 4 E4B 128K | 3.36 GB | 128K | 12 GB | GPU-only, larger model and 128K window. Best on 16 GB devices. |
| Qwen3 0.6B | 0.34 GB | 32K | 4 GB | Tiny and quick. Less reliable at multi-step research. |
| Qwen3 1.7B | 0.98 GB | 32K | 6 GB | Compact thinking model from a different family. |

All six are Apache-2.0 licensed and public. They expose tool calling, thinking and tool schemas in their LiteRT-LM exports. The actual maximum context is read from the bundle metadata at load time (`ModelInfo.maxContextTokens()`), and LocalAgent's picker is built from that value, so imported or future bundles with different limits are handled automatically.

The standard Gemma 4 and Qwen3 **mobile** bundles are limited to 32K tokens by the published LiteRT-LM exports even though the base Gemma 4 architecture supports 128K. The **128K GPU editions** are the `*-gpu.litertlm` exports from the same `litert-community` repositories: they run on LiteRT-LM's GPU engine (the official prebuilt `CLiteRTLM.xcframework` includes that executor) and advertise up to 128K tokens. They have no CPU fallback, so LocalAgent:
- labels them "GPU only" and shows an advisory on the CPU-only Simulator — downloads are never blocked,
- gives a clear error if Compute backend is set to CPU,
- skips CPU fallback when loading them on a device,
- still defaults them to a modest context (8K–16K) so first load is safe; raise that model's context window in its own settings when you need more.

The 128K GPU artisan editions are newer than the standard bundles and depend on the device's Metal runtime. If one fails to initialize on a particular device or iOS beta, use the standard 32K edition.

Even at 32K, a conversation can outlive the window after several web-research turns. LocalAgent's compaction lets chats continue indefinitely by condensing older turns into memory.

## Building

Requirements: macOS with Xcode 26+, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an iOS 17+ device or Simulator.

```sh
brew install xcodegen
xcodegen generate
open LocalAgent.xcodeproj
```

The only Swift package dependency is `google-ai-edge/LiteRT-LM`, pinned to `0.21.0`. Xcode resolves the prebuilt `CLiteRTLM.xcframework` (device arm64 + Simulator arm64) from the package's binary target.

Command-line build:

```sh
xcodebuild -project LocalAgent.xcodeproj -scheme LocalAgent \
  -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO build
```

> The Simulator slice is arm64-only, so force `ARCHS=arm64` when building for a generic Simulator destination. On a physical device, Metal GPU inference is used; the Simulator always falls back to CPU and is very slow for multi-gigabyte models.

### GitHub Actions

`.github/workflows/ios.yml` runs on `macos-26` for every push and pull request:

1. Generates the Xcode project with XcodeGen.
2. Resolves the LiteRT-LM package.
3. Builds for the iOS Simulator.
4. Runs the unit tests on the newest available iPhone Simulator.
5. Archives an unsigned device build and packages an unsigned IPA.
6. Uploads `LocalAgent-unsigned.ipa` and `LocalAgent-simulator.zip` as artifacts.

The latest unsigned IPA and Simulator app are also attached to the repository's [Releases](https://github.com/dwnw/localAgent-iOS/releases) page.

The IPA is unsigned, so install it with a sideloading tool such as AltStore, SideStore or TrollStore (or sign it with your own certificate). No restricted entitlements are used, so standard sideloading works. Large models (2.5–3.5 GB) are memory-mapped by LiteRT-LM; LocalAgent shows RAM advisories but lets you try any model — a lower-RAM phone should start with Qwen or a modest context window.

## Using LocalAgent

1. Open the **menu** (top-left) → **Models** and download a model. Gemma 4 E2B is the default recommendation. Pick a **128K** GPU edition on a physical device if you want the largest window. You can also import any `.litertlm` file downloaded from Hugging Face via **Import from Files**. Each model row links to its model settings and Hugging Face page.
2. Tap a model row or its **gear** to change settings for that model only: context window, backend, MTP, thinking, response length and sampling. Changes apply on its next turn or reload it if it is active.
3. Return to **Chat** (back button). The selected model loads automatically on the first message (or tap **Load**).
4. Ask something that needs live information. The model calls `web_search`, optionally `fetch_url`, and then streams a cited answer. Tap any compact tool step to see exactly what it searched and read.
5. Watch the context indicator above the composer. At 50% a **Compact** button appears; you can also compact from a context-full notice. Compaction summarizes older turns into memory, keeps the transcript visible, and lets the chat continue.
6. Use **menu → Settings → Agent** to switch search provider, enter an API key, test the provider, or customize the system prompt. **General** holds auto-load, theme and haptics.

### Web search providers

| Provider | Key | Notes |
| --- | --- | --- |
| DuckDuckGo | None | Default. Parses DuckDuckGo's HTML/Lite endpoints. Can be rate-limited on some networks. |
| Brave Search | Subscription token | Independent index; free tier available. Sent as `X-Subscription-Token`. |
| Tavily | API key | LLM-oriented results API. |

If DuckDuckGo is rate-limiting you, the tool returns a clear error to the model, which can report it or try another query. Add a Brave or Tavily key for heavier research use.

## Architecture

```
LocalAgent/
  App/
    LocalAgentApp.swift      SwiftUI entry point
    AppModel.swift           Chat orchestration, compaction, model selection, alerts
    RootView.swift           Tab shell
  Agent/
    WebTools.swift           Search providers, DuckDuckGo parsers, page fetcher, URL safety
    AgentTools.swift         Tool schemas, OpenApiTool bridge, event bus, activity reporting
  Services/
    LLMEngine.swift          LiteRT-LM Engine/Conversation lifecycle, streaming, fallback, replay
    ModelManager.swift       Resumable URLSession downloads, import, storage
    ModelStorage.swift       Application Support / Caches layout
    SettingsStore.swift      Persisted settings and system-prompt construction
  Models/
    ModelCatalog.swift       Model catalog, RAM gating, formatting
    ChatModels.swift         Transcript/chat models and ChatStore persistence
  Utilities/
    HTMLText.swift           Entity decoding, tag stripping, readability, truncation
    MarkdownParser.swift     Markdown block parser for model output
  Views/                     Chat (message stream, model picker, full-screen history/menu), Models (+ per-model settings), Settings
  Theme/Theme.swift          System semantic colors, brand mark, model icons
LocalAgentTests/             Parser, tool schema, persistence, prompt and replay tests
```

### How tool calling works

LiteRT-LM's `Conversation` API supports automatic tool calling. LocalAgent creates lightweight `OpenApiTool` values from `AgentToolSpec`s. When the model emits a tool call, the runtime decodes arguments, calls our tool, appends the tool response to the conversation and asks the model to continue. Our wrapper emits start/finish `ToolActivity` events on a thread-safe bus; the active stream forwards them to the UI, which shows live progress and sources. Tool failures are returned to the model as JSON errors so it can recover gracefully.

### How context compaction works

The native KV cache is fixed at engine load (`maxNumTokens`). LocalAgent never silently drops messages. When compaction is requested:

1. The transcript since the last compaction point is split into chunks sized to the active context window.
2. A temporary, tool-free, non-thinking LiteRT-LM conversation folds each chunk into a structured memory note (`User`, `Established facts`, `Open threads`, `Sources`), carrying the previous note forward.
3. A "Memory refreshed" notice is appended to the transcript. `compactedThroughCount` and `memorySummary` are saved on the chat.
4. The next native conversation is created with the memory note appended to the system prompt and only the messages after the compaction point as initial messages.

`LLMEngine.replayMessages(from:)` handles app restarts and chat switching by replaying persisted user/assistant turns into a fresh `Conversation`, skipping errors/notices and merging consecutive same-role messages.

### Runtime notes

- **Engine load** preflights the bundle with `ModelInfo` (capabilities, max context, supported backends, MTP support), then tries GPU + MTP → GPU → CPU, falling back automatically and reporting the fallback in the UI.
- **Cancellation** closes the native conversation off the main actor. The next turn rebuilds from the persisted transcript, so stopping a response never corrupts state.
- **Memory pressure** triggers an unload when no generation/compaction is running.
- **Tool activity streaming** is surfaced by our wrapper rather than the experimental tool-call token channel, avoiding dependence on preview flags.

## Testing

`LocalAgentTests` covers HTML entity/text extraction, truncation, DuckDuckGo HTML/Lite parsing, URL safety, tool argument decoding, runtime tool-schema construction via `ToolManager`, Markdown block parsing, chat persistence, settings persistence, prompt composition, initial-message replay, context choices, compaction limits and text chunking.

## Privacy

- Prompts, chat history and reasoning are processed and stored on-device only.
- Search queries are sent only to the selected search provider when the model calls `web_search`.
- Page URLs are fetched directly from the device when the model calls `fetch_url`; localhost, link-local and private-network targets are blocked. Public HTTP and HTTPS pages can be read, which is why App Transport Security allows arbitrary loads for this read-only fetcher.
- Downloads come from Hugging Face (`litert-community` repositories).
- Chat transcripts are stored in Application Support on-device. Downloaded models are excluded from backups.

## Licenses

LocalAgent is provided as-is. Gemma 4 and Qwen3 model weights are Apache-2.0; LiteRT-LM is Apache-2.0. See the respective repositories for details.
