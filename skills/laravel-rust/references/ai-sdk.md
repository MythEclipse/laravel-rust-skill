> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# AI SDK

Official guide: `ai` (new in 0.5.0).

The AI SDK is an optional Cargo feature (`ai`) giving one API over OpenAI, Anthropic, Gemini,
ElevenLabs, xAI, TypeSafe, Ollama, Laravel Cloud, and any OpenAI-compatible endpoint: prompts and
agents with tools and structured output, SSE streaming, stored conversations, tool approvals,
images, audio, transcriptions, embeddings (also vector queries), and classification.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Forgetting the feature. ✅ `laravel-rust = { version = "0.7", features = ["ai"] }`; without it none of `laravel::ai` exists.
- ❌ Hard-coding a model ID on an agent that runs behind failover. ✅ Use `Model::Cheapest`, `Model::Balanced`, or `Model::Smartest` so each provider resolves its own tier model.
- ❌ Building a `TextProvider` yourself when a built-in provider fits. ✅ Configure providers through `.env` (`AI_PROVIDER`, `*_API_KEY`, `*_MODEL`) or `Ai::from_env(env)` in `src/app.rs`.
- ❌ Registering a tenant's key globally. ✅ Pass a runtime provider (`Anthropic::with_api_key(key)`) per call, or return it from `Agent::options`; Laravel never caches it in the registry.
- ❌ Letting tests reach a live provider. ✅ `MyAgent::fake()` / `ai::fake()` plus `.prevent_stray_prompts()`, and the `ai::fake_*()` fakes for images, audio, transcriptions, embeddings, and classification.
- ❌ Parsing prose into structs. ✅ Derive `ai::Schema` and set `output = YourStruct` on `#[ai::agent]` (or `.output::<T>()` on `ai::agent`).
- ❌ Letting a sensitive tool run unguarded. ✅ `#[ai::tool(approve)]` or `approve = predicate`; resume with `Decisions` after the user confirms.
- ❌ Assuming a tool error reaches the model with its details. ✅ `4xx` (`laravel::abort_with(404, ..)`) and argument validation errors go back to the model; `5xx`/unexpected errors are reported via `laravel::report` and the model sees `"The tool call failed."`.
- ❌ Tool parameters without types/doc comments. ✅ The parameter's type, doc comment, and `#[validate(..)]` rules become the JSON Schema sent to the model.
- ❌ Calling a vector query with a string on a build without the `ai` feature. ✅ Without `ai`, pass an embedding vector (`Vec<f32>`, `&[f32]`, `db::Vector`, `ai::Embedding`) to `db::vector` / `similar_to`.
- ❌ `provider = "anthropic"` for embeddings. ✅ Anthropic has no embeddings endpoint — set `AI_EMBEDDINGS_PROVIDER` (`laravel-cloud`, `openai`, `gemini`, `ollama`, ...).
- ❌ Expecting the Laravel Cloud gateway to run provider tools. ✅ `laravel-cloud` refuses `web_search()`/`web_fetch()`/`code_execution()`/`file_search()` before sending.
- ❌ Using `max_steps(1)` for a one-step tool-calling turn. ✅ Use `max_steps(2)` with `.stop_when(Stop::after_steps(1))` — see "Migrating a manual tool loop" below.
- ❌ Filtering `web_search()` by domain on an agent that runs on Gemini. ✅ Since 0.7.0 OpenAI and xAI follow the domains you allow or block (e.g. `web_search().allow_domains([..])`); Gemini can't filter by domain, so a request that includes a domain filter now fails instead of searching every site — remove the filter from Gemini agents.
- ❌ Attaching a PDF, audio, or other non-image file with `Attachment::from_url` to an OpenAI-compatible provider. ✅ Since 0.7.0 those providers receive files (not just images), but a non-image can't be attached by URL — `Attachment::from_url` returns an error for one; attach the file's contents (`from_bytes` / `from_storage` / `from_path`) instead.
- ❌ Deleting files attached from a storage disk or local path once the first reply is sent. ✅ Since 0.7.0 a stored conversation keeps a reference to each such attachment and re-reads the file on later turns — keep the files for as long as the conversation may continue (uploads are still saved with the message).

## Configuration

```toml
[dependencies]
laravel-rust = { version = "0.7", features = ["ai"] }
```

Provider selection is by environment variable. Text defaults to `AI_PROVIDER`; each capability
has its own:

```ini
AI_PROVIDER=laravel-cloud
AI_EMBEDDINGS_PROVIDER=laravel-cloud
AI_CLASSIFICATION_PROVIDER=laravel-cloud
AI_IMAGES_PROVIDER=gemini
AI_AUDIO_PROVIDER=openai
AI_TRANSCRIPTION_PROVIDER=openai
```

Built-in providers: `laravel-cloud` (default for text, embeddings, classification),
`anthropic`, `openai`, `gemini`, `xai`, `ollama`, plus `eleven` for audio/transcription and
`typesafe` for classification. Any other name is a provider you registered in configuration.

| Provider | Env | Notes |
|---|---|---|
| `laravel-cloud` | `LARAVEL_CLOUD_MODEL_GATEWAY_API_KEY` | `provider/model` IDs (`anthropic/claude-sonnet-5-5`); `LARAVEL_CLOUD_MODEL_GATEWAY_URL` overrides `https://gateway.laravel.cloud`; `LARAVEL_CLOUD_MODEL`, `_CHEAPEST_MODEL`, `_SMARTEST_MODEL`, `_EMBEDDING_MODEL` (default `amazon/nova-2-multimodal-embeddings`), `_CLASSIFICATION_MODEL` (default `cloudflare/clef-2`) |
| `anthropic` | `ANTHROPIC_API_KEY` | `ANTHROPIC_MODEL`, `ANTHROPIC_CHEAPEST_MODEL`, `ANTHROPIC_SMARTEST_MODEL`, `ANTHROPIC_BASE_URL` |
| `openai` | `OPENAI_API_KEY` | `OPENAI_MODEL`, `OPENAI_CHEAPEST_MODEL`, `OPENAI_SMARTEST_MODEL`, `OPENAI_EMBEDDING_MODEL` (`text-embedding-3-small`), `OPENAI_EMBEDDING_DIMENSIONS`, `OPENAI_IMAGE_MODEL`, `OPENAI_AUDIO_MODEL`, `OPENAI_TRANSCRIPTION_MODEL` |
| `gemini` | `GEMINI_API_KEY` | `GEMINI_MODEL`, tier models, `GEMINI_EMBEDDING_MODEL` (`gemini-embedding-2`), `GEMINI_CLASSIFICATION_MODEL` (`gemini-decision-2`), media models, `GEMINI_URL` |
| `eleven` | `ELEVENLABS_API_KEY` | audio/transcription only; `ELEVENLABS_AUDIO_MODEL` (`eleven_multilingual_v2`), `ELEVENLABS_TRANSCRIPTION_MODEL` (`scribe_v2`), `ELEVENLABS_URL` |
| `xai` | `XAI_API_KEY` | `XAI_MODEL`, tier models, `XAI_IMAGE_MODEL` (`grok-imagine-image-2.0`), `XAI_URL` |
| `typesafe` | `TYPESAFE_API_KEY` | classification only; `TYPESAFE_CLASSIFICATION_MODEL` (`jev-1.14.0`), `TYPESAFE_URL` |
| `ollama` | — | OpenAI-compatible Chat Completions; `OLLAMA_URL` (default `http://localhost:11434/v1`), `OLLAMA_MODEL`, `OLLAMA_EMBEDDING_MODEL` |

Each provider defines default text models per tier — `Model::Cheapest`, `Model::Balanced` (used
when no model is set), `Model::Smartest` — e.g. Anthropic `claude-haiku-5-5` /
`claude-sonnet-5-5` / `claude-fable-5-2`, OpenAI `gpt-6-luna` / `gpt-6.2-sol` / `gpt-6.3-astra`,
Gemini `gemini-3.5-flash-lite` / `gemini-4-hydrogen` / `gemini-4-carbon`, xAI
`grok-4.20-non-reasoning` / `grok-4.7` / `grok-4.7`, Ollama `llama3.2` for all three.

Since 0.6.0 `Ai::supports(name, modality)` reports whether a provider (or failover list) handles a
modality — `Modality::Text`, `Image`, `Audio`, `Transcription`, `Embeddings`, `Classification`
(e.g. `ai.supports("xai", Modality::Image)`); an unknown provider returns `false`.

### Anthropic beta headers

Anthropic ships some features as beta behind an `anthropic-beta` HTTP header. Add it (or any
custom header) by customizing the `anthropic` provider in `src/app.rs` (since 0.6.0; the
`Anthropic` config struct gained `headers`):

```rust
use laravel::config::ai::{Ai, Anthropic};

.with_config(|config, env| {
    let mut ai = Ai::from_env(env);

    ai.add_provider(
        "anthropic",
        Anthropic::from_env(env)
            .header("anthropic-beta", "server-side-fallback-2026-07-01"),
    );

    config.set(ai);
})
```

Several beta features go in one header, comma-separated. To send the header on only some prompts,
register the configuration under its own provider name and select it with `.provider(...)`. If a
beta feature also wants a body field, pass it under `anthropic` with `provider_options`:

```rust
use laravel::ai::{self, ProviderOptions};
use serde_json::json;

let options = ProviderOptions::new()
    .set("anthropic", "fallbacks", json!("default"));

let response = ai::prompt("What drives the vacancy loss in this deal?")
    .provider("anthropic")
    .provider_options(options)
    .await?;
```

### Providers and failover

Customize `laravel::config::ai::Ai` in `src/app.rs` when env is not enough — OpenAI-compatible
gateways, or automatic failover:

```rust
use laravel::config::ai::{Ai, OpenAiCompatible, ProviderConfig};

.with_config(|config, env| {
    let mut ai = Ai::from_env(env);

    ai.add_provider(
        "groq",
        OpenAiCompatible::new("https://api.groq.com/openai/v1")
            .api_key(env.get("GROQ_API_KEY").unwrap_or_default())
            .default_model("llama-3.3-70b-versatile"),
    );

    ai.add_provider("resilient", ProviderConfig::failover(["anthropic", "openai", "groq"]));
    ai.default = "resilient".into();

    config.set(ai);
})
```

A failover provider tries each target in order on transient failures (`429`, `529`, `5xx`,
connection failure). It never retries `400` and never switches once a stream has sent tokens.
Since 0.6.0 failover retries only the failed step, so an agent never runs its tools twice.
With a failover list, pass a tier (`Model::Cheapest`) instead of a model ID.

### Runtime providers and user keys

For multi-tenant keys, pass a built-in provider config directly to `.provider(...)` — it is
built for that one run and never cached in the registry:

```rust
use laravel::ai;
use laravel::config::ai::Gemini;

let response = ai::prompt(format!("Summarize this document:\n\n{text}"))
    .provider(Gemini::with_api_key(api_key))
    .await?;
```

Every built-in provider has `with_api_key` (`Anthropic`, `OpenAi`, `Gemini`, `LaravelCloud`) plus
`base_url` / `default_model` setters; OpenAI-compatible endpoints use
`OpenAiCompatible::new(url).api_key(key)`. Chain `.fallback(...)` to fail over across mixed
runtime/configured providers:

```rust
ai::prompt(question)
    .provider(Anthropic::with_api_key(anthropic_key))
    .fallback(Gemini::with_api_key(gemini_key))
    .fallback("openai")
    .model(Model::Balanced)
    .await?;
```

For a reusable agent, store the key on the struct and return it from `Agent::options`; Laravel
reuses that provider across every step of the tool loop:

```rust
impl Agent for WorkspaceAssistant {
    type Output = String;
    fn instructions(&self) -> String { "You answer questions about this workspace.".into() }
    fn options(&self) -> AgentOptions {
        AgentOptions::default().provider(Anthropic::with_api_key(&self.api_key))
    }
}
```

A custom `TextProvider` instance goes through `ai::custom_provider(instance)` or
`ProviderTarget::custom_named("name", instance)`. `ai::fake()` still intercepts runtime providers.

### Custom providers

Implement `TextProvider` (only `stream_step` is required; `generate_step` collects it) and
register the driver on `app.ai()`:

```rust
use laravel::ai::{StepEvent, StepRequest, StepResponse, StepStream, TextProvider};

impl TextProvider for InternalGateway {
    async fn stream_step(&self, request: &StepRequest) -> laravel::Result<StepStream> {
        let reply: GatewayReply = client::post(&self.endpoint)
            .json(json!({ "model": request.model, "messages": request.messages }))
            .await?
            .json()?;

        let response = StepResponse::text(&reply.text, &request.provider, &request.model);
        let stream = futures_util::stream::iter([
            Ok(StepEvent::TextDelta { id: "0".into(), delta: reply.text }),
            Ok(StepEvent::Finish(response)),
        ]);

        Ok(Box::pin(stream))
    }
}

// src/app.rs
ai.add_provider("gateway", ProviderConfig::custom("internal-gateway").default_model("internal-v1"));
app.ai().extend("internal-gateway", async |_app, _definition| {
    Ok(InternalGateway { endpoint: "https://llm.internal".into() })
});
```

`stream_step` yields `StepEvent` items ending with `StepEvent::Finish(StepResponse)` (text,
provider, model). A package registers the driver in its service provider's `register`.

Since 0.6.0 three custom-provider types carry a new field: `Step` and `StepResponse` have
`raw_usage` (the provider's own `usage` JSON, `serde_json::Value::Null` when unset),
`ProviderError` has `usage` (`Option<Usage>`, `None` when the provider didn't report usage on a
failed call), and `Event::StreamStart` has `conversation_id` (`Option`, `None` when unset). Struct
literals or exhaustive matches need the new fields; match `StreamStart { .. }` or end the pattern
with `..`.

## Prompts

```rust
use laravel::ai;

let summary = ai::prompt("Summarize this changelog in two bullets.").await?.output;

let response = ai::agent("You are a terse technical editor.")
    .prompt("Tighten this paragraph: ...")
    .await?;
```

`ai::prompt` and `ai::agent(instructions)` return a `PendingPrompt` — `.await` it or `.stream()`
it. Options on the builder: `.provider(..)`, `.model(..)` (ID or tier), `.temperature(..)`,
`.top_p(..)`, `.max_tokens(..)`, `.max_steps(..)`, `.timeout(30.seconds())`, `.reasoning(ReasoningEffort::Low | Medium | High)`, `.fallback(..)`, `.tool(..)`, `.attach(..)`.

### Attachments

`ai::Attachment` goes to `.attach(...)` on any `PendingPrompt` (and to `ai::embed`,
`ai::classify`, `ai::image`, `ai::transcribe`):

| Constructor | Source |
|---|---|
| `Attachment::from_bytes(bytes, "application/pdf")` | in-memory bytes |
| `Attachment::from_url("https://example.com/screen.png", "image/png")` | remote URL |
| `Attachment::from_storage("invoices/2026-04.pdf")` | default storage disk (infers MIME/name) |
| `Attachment::from_storage_disk("s3", "reports/q1.pdf")` | named disk |
| `Attachment::from_path("resources/terms.pdf")` | local path relative to base path |
| `Attachment::from_upload(&input.receipt)` | a multipart `UploadedFile` (or pass `&input.receipt` directly) |

Chain `.name("invoice-42.pdf")` / `.content_type("application/pdf")` to override the inferred
values. Storage and path attachments are read lazily when the prompt runs.

Since 0.7.0 OpenAI-compatible providers receive PDFs, audio, and other files, not just images.
A non-image file can't be attached by URL, so `Attachment::from_url` returns an error for one —
attach its contents instead (`from_bytes`, `from_storage`, `from_path`, or `&UploadedFile`).

## Agents

By convention agents live in `src/ai/agents/`, shared tools in `src/ai/tools/` (or next to the
agent).

### Defining

Unit struct with fixed options — `#[ai::agent(...)]` on the struct:

```rust
// src/ai/agents/ticket_summarizer.rs
use laravel::ai::{self, Agent};

#[ai::agent(
    provider = "anthropic",
    model = "claude-sonnet-5-5",
    instructions = "Summarize incoming support tickets in two concise sentences.",
    max_steps = 4,
)]
pub struct TicketSummarizer;
```

Per-invocation state or dynamic instructions — implement `Agent` and put `#[ai::agent]` on the
`impl`:

```rust
pub struct BillingAgent {
    pub account_id: i64,
}

#[ai::agent(provider = "anthropic", model = "claude-sonnet-5-5", max_steps = 10, timeout = 60.seconds())]
impl Agent for BillingAgent {
    fn instructions(&self) -> String {
        format!("You assist account #{} with invoices and refunds.", self.account_id)
    }
}
```

Attribute options include `provider`, `model`, `instructions`, `output`, `tools`, `middleware`,
`max_steps`, `timeout`, `tool_call_concurrency`, `max_conversation_messages`,
`cache_instructions`, `cache_tool_definitions`. Any of them can be overridden per call on the
`PendingPrompt` (`.model(..)`, `.max_steps(..)`, ...).

### Invoking and inspecting

```rust
use laravel::ai::Agent;

let response = TicketSummarizer.prompt(&ticket.body).await?;
let summary = &response.output;
```

`Response<T>`: `output` (`String`, or the structured type), raw final-step `text`, `reasoning`,
`citations`, `provider`, `model`, `usage`, `steps`, `stopped_by`, `conversation_id`,
`pending_approvals`. Plain-text outputs implement `Display` / `AsRef<str>`.

`usage`: `input_tokens` (includes cached), `output_tokens` (includes reasoning),
`total_tokens()`, optional `cache_read_input_tokens`, `cache_write_input_tokens`,
`reasoning_tokens`, and `uncached_input_tokens()`.

Some providers report cost-relevant details that aren't token counts (Anthropic's `speed`, its
web search count). Each step's `raw_usage` holds the provider's own `usage` object as a
`serde_json::Value`:

```rust
for step in &response.steps {
    let speed = step.raw_usage["speed"].as_str();
    let searches = step.raw_usage["server_tool_use"]["web_search_requests"].as_u64();

    tracing::info!(step = step.number, speed, searches, "Step finished");
}
```

Keys differ between providers; a key the provider didn't send reads as `null`, so `as_str` /
`as_u64` return `None` for it.

`response.stopped_by`: `StoppedBy::Model` (finished), `MaxSteps`, `StopCondition`,
`Middleware`, `Approval`, and others.

### Returning responses from handlers

`Response<T>` implements `IntoResponse`: `Response<String>` returns `200 OK` plain text, a
structured `Response<T>` returns `200 OK` JSON, and a response paused for tool approval returns
`202 Accepted` JSON with `pending_approvals`. Awaiting `.prompt(..).await` waits for the whole
generation; `.stream()` sends tokens as they arrive.

```rust
pub async fn summarize(Valid(input): Valid<SummarizeTicket>) -> laravel::Result<ai::Response<String>> {
    TicketSummarizer.prompt(&input.ticket).await
}
```

### Prompt caching

`#[ai::agent(model = "...", cache_instructions, cache_tool_definitions)]` marks long
instructions and tool definitions for provider-side caching (Anthropic maps them to ephemeral
`cache_control` breakpoints). `usage.cache_write_input_tokens` / `cache_read_input_tokens`
report hits.

## Streaming

### HTTP streams

`PendingPrompt::stream()` returns a `Stream<T>` that implements `IntoResponse` — return it from
any handler:

```rust
use laravel::ai::{self, Stream};

pub async fn chat(message: String) -> Stream<String> {
    ai::agent("You are a helpful assistant.").prompt(message).stream()
}
```

Default SSE events: `stream_start`, `text_delta`, `tool_call`, `tool_result`, `step_finish`,
`finished` (JSON payloads; `tool_result` with `preliminary: true` carries progress from
`ToolContext::progress`).

Wire formats for existing frontend libraries: `.stream().vercel()` (Vercel AI SDK protocol,
`x-vercel-ai-ui-message-stream: v1`, `useChat`-compatible) and `.stream().ag_ui()` (AG-UI, for
CopilotKit). Some AG-UI clients (TanStack AI) send their own `threadId`/`runId` and expect them
back: by default Laravel reports the conversation's ID as `threadId` and generates a new `runId`
per prompt — pass `.ag_ui().thread_id(..).run_id(..)` to echo the client's IDs instead. When a
browser disconnects mid-stream, Laravel cancels the upstream provider request.

To record how a streamed response ends (since 0.6.0), attach `on_finish` (receives the final
`Response<T>`), `on_error` (receives the error when the stream fails, e.g. the provider is
overloaded partway through), and `on_abort` (the browser disconnected first):

```rust
use laravel::ai::{self, Stream};

pub async fn chat(message: String) -> Stream {
    ai::prompt(message)
        .stream()
        .on_finish(async |response| record_usage(response.usage).await)
        .on_error(async |error| record_failure(&error).await)
        .on_abort(|| tracing::info!("client disconnected mid-stream"))
}
```

### Consuming streams in Rust

`Stream<T>` is a `futures_util::Stream<Item = laravel::Result<Event<T>>>`; iterate events,
attach `.on_finish(..)` / `.on_error(..)` / `.on_abort(..)`, or `.finish().await` for the final `Response<T>`:

```rust
use futures_util::StreamExt;
use laravel::ai::{self, Event};

let mut stream = ai::prompt("Write a haiku about Rust.").stream();
while let Some(event) = stream.next().await {
    if let Event::TextDelta { delta, .. } = event? {
        print!("{delta}");
    }
}
```

`Event<T>` variants: lifecycle `StreamStart`, `StepStart`, `StepFinish(Step)`,
`Finished(Response<T>)`; text `TextStart`, `TextDelta { id, delta }`, `TextEnd`; reasoning
`ReasoningStart/Delta/End`; tools `ToolInputStart`, `ToolInputDelta`, `ToolInputError`,
`ToolCall(ToolCall)`, `ToolResult { result, preliminary }`, `ToolApprovalRequest { pending_approvals }`;
provider metadata `ProviderTool`, `Citation(Citation)`. Since 0.6.0 `Event::StreamStart` also
carries `conversation_id` (an `Option`, `None` when unset); match `StreamStart { .. }` or name the
field.

### Broadcasting streams

From a queued job, `.broadcast(Channel::private("reports.42")?)` publishes each event to the
channel under its event name and resolves to the final `Response<T>`.

## Storing conversations

Agent calls are stateless by default. To persist multi-turn history, add the tables with
`laravel::ai::tables!()` in a migration (file
`database/migrations/0001_01_01_000004_create_agent_conversations_tables.rs`):

```rust
laravel::ai::tables!();
```

Then scope to an owner with `.for_user(&user)` (a model ref or a `(type, id)` tuple). The first
turn creates a conversation, derives a `title`, and returns the UUIDv7 in
`response.conversation_id`; later turns pass it to `.resume(&id)`:

```rust
let first = SupportAgent.for_user(user).prompt("Hi, my name is Taylor.").await?;
let id = first.conversation_id.expect("conversation created");

let second = SupportAgent.for_user(user).resume(&id).prompt("What is my name?").await?;
```

- Optional ID: `.conversation(input.conversation_id)` on an agent (or
  `.conversation(id, &user)` on a one-off prompt) starts a new conversation when `None`.
- Ownership: resuming a conversation owned by someone else aborts `404`.
- Messages are saved as each step finishes, so a failed run keeps the prompt and completed tool
  calls.
- Attachments: since 0.7.0 a message with attachments from a storage disk or local path stores a
  reference to each file and reads it again on later turns — keep those files for as long as the
  conversation may continue. If a file is gone, Laravel tells the model the attachment is no
  longer available and continues. Uploaded files are still saved in the database with the message,
  so for large uploads store the file first and attach it with `Attachment::from_storage`.
- Load window: the most recent 100 messages by default; `max_conversation_messages` on the
  agent or `.max_conversation_messages(n)` per call (trims a leading orphaned tool result).
- Prune: `ai::prune_conversations(30.days()).await?` deletes inactive conversations and returns
  the count (run it from a scheduled task).
- Metadata: `.meta(json!({ "ticket_id": ticket.id }))` merges into `agent_conversations.meta`
  and `agent_conversation_messages.meta`.

Tables: `agent_conversations` (`id` UUIDv7 PK, `participant_type`, `participant_id`, `title`,
`meta` JSON, `created_at`, `updated_at`; indexed on `(participant_type, participant_id,
updated_at)` and `(updated_at)`) and `agent_conversation_messages` (`id` auto-increment,
`conversation_id`, `agent`, `role`, `status` = `completed|awaiting_approval|failed`, `content`,
`payload` full serialized `Message` JSON, `usage` JSON, `meta` JSON with `provider`, `model`,
`invocation_id`, `citations`, `created_at`).

## Structured output

Derive `ai::Schema` on a `Serialize + Deserialize` struct and pass it to `output` in
`#[ai::agent]`. Laravel generates a JSON Schema from your struct, sends it to the model, and
parses the reply into your type:

```rust
use laravel::ai::Schema;

#[derive(Debug, Clone, Serialize, Deserialize, Schema)]
pub struct TicketTriage {
    pub summary: String,
    pub confidence: u8,
    pub assignee: Option<String>,
}

#[ai::agent(
    model = "claude-sonnet-5-5",
    instructions = "Classify incoming customer support tickets.",
    output = TicketTriage,
)]
pub struct TriageAgent;
```

`TriageAgent.prompt(..).await?.output` is a `TicketTriage`. Ad-hoc: `ai::agent(..).output::<TicketTriage>().prompt(..)`.
Enums deriving `ai::Schema` work as fields or as the output (respecting `#[serde(rename_all)]`);
doc comments become JSON Schema `description`s. Add `#[validate(min = .., max = .., min_length,
max_length, min_items, max_items, pattern)]` (also `min_value`/`max_value`) for tighter bounds.
On malformed JSON or a failed constraint Laravel appends the error and retries once when step
budget remains; then returns `ai::InvalidOutput`.

## Tools

### Defining tools

`#[ai::tool]` on an `async fn`; the function body runs inside the Laravel application context
(DB, cache, storage, `Inject<T>` all work). Parameter types, doc comments, and `#[validate(..)]`
rules become the JSON Schema:

```rust
use laravel::ai::{self, Agent, Tools};
use serde_json::{Value, json};

/// Look up an order's current status.
#[ai::tool]
async fn lookup_order(
    /// Numeric order ID to inspect.
    #[validate(min = 1)]
    order_id: u64,
) -> laravel::Result<Value> {
    let order = Order::find_or_fail(order_id as i64).await?;
    Ok(json!({ "order_id": order.id, "status": order.status }))
}

#[ai::agent(model = "claude-sonnet-5-5")]
impl Agent for SupportAgent {
    fn instructions(&self) -> String { "Answer questions about customer orders.".into() }
    fn tools(&self) -> Tools<Self> { ai::tools![lookup_order] }
}
```

Infallible tools may omit `laravel::Result`. Attach a tool to one call with `.tool(..)`
(`ai::tools::web_search()` etc. can be mixed in). The original function stays callable in unit
tests.

Injected parameters (not in the schema): a leading `&MyAgent` (shared reference — tools may run
concurrently), `Inject<T>`, `Section<T>`, and `ToolContext` (`invocation_id`, `tool_call_id`,
`step_number`, and `ctx.progress(msg)` which streams a `tool_result` event with
`preliminary: true` — a no-op when not streaming).

### Concurrency and errors

Parallel tool calls run concurrently and return in request order. `tool_call_concurrency = 4`
on the agent or `.tool_call_concurrency(4)` per prompt caps concurrency; `#[ai::tool(sequential)]`
forces a tool to run alone. `4xx` errors (`laravel::abort_with(404, "..")`) and validation errors
go back to the model as failed results; `5xx`/unexpected errors are reported and the model sees
`"The tool call failed."`.

### Sub-agents

`ai::tools::agent("billing_specialist", "description", BillingSpecialist::default)` exposes any
`Agent` as a tool; the parent calls it with a `prompt` string. A closure can capture parent
state (`move || BillingSpecialist { tenant_id }`). A structured sub-agent output is serialized
to JSON automatically.

### Dynamic and provider tools

`Tool::dynamic(name, description, json_schema, |ctx, args| async move { Ok(ToolOutput::text(..)) })`
builds a schema at runtime (MCP tools, DB-defined webhooks). Provider tools live in
`laravel::ai::tools`: `web_search().max_uses(3)`, `web_fetch()`, `code_execution()`,
`file_search(store_ids)`; combine with `Tools::new().with(..)`. The Laravel Cloud gateway refuses
provider tools.

Since 0.7.0 tools can return images and files to the model on every provider, not only text: a
tool may return `ToolOutput::Content(vec![..])` with `ai::ContentPart::Text { .. }` and
`ai::ContentPart::Attachment(Attachment::from_storage(..))` parts (also `ToolOutput::content(parts)`).

`web_search()` accepts domain filters — `web_search().allow_domains(["rust-lang.org"])`, and
`ProviderTool::WebSearch` carries `allowed_domains` / `blocked_domains` fields. Since 0.7.0
OpenAI and xAI honor allow/block lists; Gemini can't filter by domain, so a request with a domain
filter now fails — drop the filter from Gemini agents.

### Tool choice and repair

`.tool_choice(ToolChoice::Required | ToolChoice::tool("lookup_order") | ToolChoice::None)`
forces a tool on the first step (then reverts to automatic). `repair_unknown_tools(true)` turns a
hallucinated tool name into a recoverable error listing available tools; `.repair_tool_call(|failed| async move { Ok(Some(fixed)) })`
maps aliases or fixes JSON.

### Migrating a manual tool loop

When replacing a hand-rolled OpenAI-compatible tool loop with the SDK while keeping an outer
retry/fallback/trace loop, drive one model step per outer iteration and let the SDK own the
provider request, tool definitions, tool dispatch and message history:

```rust
use laravel::ai::{Agent, Stop, Tool, ToolChoice, Tools};
use laravel::config::ai::OpenAiCompatible;

#[ai::agent(max_steps = 2, tool_choice = laravel::ai::ToolChoice::Auto)]
impl Agent for CodingAgent {
    fn instructions(&self) -> String { .. }
    fn tools(&self) -> Tools<Self> {
        Tool::dynamic("terminal", description, parameters, |ctx, args| async move { .. })
    }
}

let response = CodingAgent { .. }
    .with_messages(messages.to_vec())
    .provider(OpenAiCompatible::new(&base_url).api_key(&api_key))
    .model(&model)
    .max_steps(2)
    .stop_when(Stop::after_steps(1))
    .tool_choice(ToolChoice::Auto)
    .tool_call_concurrency(1)
    .repair_unknown_tools(true)
    .timeout(remaining)
    .await?;
messages = response.messages;
```

- **`max_steps(1)` skips every tool call.** On the last allowed step the runner sets
  `is_final_step`, returns `"The agent reached its maximum number of steps without running this tool call."`
  for each call, and never invokes the tool handler. `max_steps(2)` plus
  `.stop_when(Stop::after_steps(1))` executes the tools on step 0 and stops before a second
  provider request.
- `laravel::ai::Tool` is the dynamic-tool constructor; `ai::tools` is the module of built-in
  provider tools, not the `Tool` struct's path.
- `PendingPrompt` implements `IntoFuture`, so awaiting it yields `Result<Response>` directly.
  To bound it with `tokio::time::timeout`, pass `async { prompt.await }`.
- With `repair_unknown_tools(true)`, a hallucinated name becomes a failed tool result whose text is
  `"Tool '<name>' does not exist. Available tools: ..."`. Normalize it in `response.messages`
  when callers or prompts depend on a narrower error contract.
- Classify SDK errors by downcasting to `ProviderError` (`status`, `message`, `failoverable`,
  `usage` — since 0.6.0 the provider's reported usage on a failed call, `Option<Usage>`),
  `RateLimited`, `Overloaded`, and `InsufficientCredits`; treat auth failures as permanent and
  failoverable/rate-limited/overloaded errors as transient.
- AI SDK calls require a booted application context: use `#[laravel::test]` in tests and run from the serve/worker process, not a bare `#[tokio::test]`.
- `PendingPrompt::model` takes `impl Into<Model>`: pass `&str` (`.as_str()`), not `&String`. Calling `.prompt()` on an `#[ai::agent]` impl requires `use laravel::ai::Agent;` in scope.
- `response.usage.input_tokens` defaults to `0` when the provider omits usage; map `0` back to `None` when populating an `Option<i32>` token column so absent usage is not recorded as zero.
- Generate any external tool-definition JSON from the same `ai::tools![...]` value as `Agent::tools()`; a second hand-written catalog drifts from the `#[ai::tool]` parameters and doc comments.
- Keep `is_configured()` / API-key guards on the outer app entry point, not on the path under test: with `ai::fake()` scripted, calling the agent directly (`MyAgent::new(deps).prompt(..)`) exercises the SDK wiring even when CI has no `.env` API key. Verify with `env -u AI_LLM_API_KEY cargo test` before pushing.

## Controlling the step loop

### prepare_step and stop_when

`prepare_step(&self, step: PendingStep) -> Result<PendingStep>` can inspect completed steps and
change the next one (`step.with_model(..)`, `.without_any_tools()`, `.with_max_tokens(..)`,
`.with_messages(..)`, `.replace_history(..)`). `stop_when(&self) -> Vec<Stop>` with
`Stop::after_steps(n)`, `Stop::on_token_budget(n)`, `Stop::on_tool_call("finish")`,
`Stop::on_any_tool_call([..])`, `Stop::when(|ctx| ..)`. Both are also chainable per call
(`.prepare_step(|step| async move { .. })`, `.stop_when([..])`).

```rust
async fn prepare_step(&self, step: PendingStep) -> laravel::Result<PendingStep> {
    if step.number >= 3 {
        return Ok(step.with_model("claude-opus-5-5").without_any_tools());
    }
    Ok(step)
}
```

### Pruning messages

`ai::prune_messages(step.messages(), &Prune::default().reasoning(Keep::LastMessages(1)).tool_calls(Keep::LastMessages(4)))`
trims old reasoning/tool payloads for the provider only (persisted conversations untouched); feed
it to `step.replace_history(pruned)` (or `with_messages` for one step). Keeps tool calls paired
with results.

### Step middleware

Implement `ai::Middleware` (`async fn handle(&self, step: PendingStep, next: Next) -> Result<StepResult>`):
`next.run(step).await?` to proceed, `StepResult::respond(response)` to short-circuit (cache),
`StepResult::stop()` to end with `StoppedBy::Middleware`; `result.on_complete(|response| ..)`.
Attach via `#[ai::agent(middleware = [..])]`, `Agent::middleware`, or `.middleware(..)` /
`ai::middleware![..]` per call.

## Tool approvals

`#[ai::tool(approve)]` always pauses; `#[ai::tool(approve = predicate)]` pauses only when the
predicate (shared refs `&u64`, `&String`) returns `Some(Approval::required(reason))` (`None` runs
immediately). Per agent override with `send_notification::tool().without_approval()` /
`.require_approval("..")`. Approving a tool call doesn't check that the user may perform the
action — authorize inside the tool (`user.authorize(OrderPolicy::refund, &order).await?`), as in a
route handler.

When gated, `prompt().await` does not run the tool: `response.is_awaiting_approval()` is true
and `response.pending_approvals` holds each `PendingApproval` (`id`, `tool`, `arguments`,
`reason`). Resume:

```rust
use laravel::ai::{Decision, Decisions};

let decisions = Decisions::new()
    .with("call_abc", Decision::approve())
    .with("call_def", Decision::reject("The invoice must be retained."));

let response = BillingAgent { account_id: user.account_id }
    .for_user(&user)
    .resume(conversation_id)
    .approvals(decisions)
    .await?;
```

Also `Decisions::edit("call_abc", json!({ .. }))`, `Decisions::approve(id)`,
`Decisions::approve_all()`, `Decisions::reject(id, reason)`, `Decisions::reject_all(reason)`,
`.approve_remaining()` / `.reject_remaining(..)`. Without DB conversations, store
`paused.messages` and call `.resume_approvals(paused.messages, decisions)`. A rejection reason
goes back to the model as a tool result; an empty reason (`""`) stops the loop without another
model call. Every pending call needs a decision — stale/missing/unknown IDs fail with `409`
`ApprovalMismatch`. Streaming emits `tool_approval_request` (SSE), native approval parts
(`.vercel()`), or interrupts (`.ag_ui()`).

Approvals + durable workflows: `Response`, `Message`, `Decisions` implement `Serialize`/
`Deserialize`, so a `#[workflow]` step can run the agent, `run.wait_for::<Decisions>(token)`
until a reviewer responds, then `resume_approvals(paused.messages, decisions)` in the next step;
deliver with `workflow::resume(token, Decisions::approve_all())`. Wait tokens are identifiers,
not secrets — protect the approval route (authorization or a signed URL).

## Images

`ai::image("prompt").await?` returns an `ImageResponse`: `bytes() -> &[u8]`, `mime_type()`,
`to_data_url()`, `usage` (`total_tokens()`, `image_input_tokens`, `image_output_tokens`),
`provider`, `model`. With `laravel::prelude::*`, `"prompt".to_image()` does the same. Aspect:
`.square()`, `.portrait()`, `.landscape()`, `.size("16:9")`; quality `ImageQuality::Low|Medium|High`;
`.timeout(90.seconds())` (default 120 s). Providers: `gemini`, `openai`, `xai`, any
`OpenAiCompatible`.

Editing: `.attach(&input.photo)` / `.attachments([..])` with an `Attachment`, path, URL, bytes, or
`&UploadedFile`; `.mask(Attachment::..)` (OpenAI). Multiple images: `.provider_option("openai",
"n", json!(4))` then iterate `response.images` (`len()`, `first()`). Failover:
`.provider(ai::failover(["gemini", "openai"]))` or a runtime config `OpenAi::with_api_key(..)`.

Storing: `image.store("posters").await?` / `.store_as("posters", "lisbon.png").disk("public").await?`
returns the written path (default disk unless `.disk(..)`). Generation is slow — prefer a queued
job.

## Audio

`ai::audio("text").await?` returns an `AudioResponse` (`bytes()`, `mime_type()`, `to_data_url()`,
`usage`, `provider`, `model`); `"text".to_audio()` from the prelude. Voice: `.female()`,
`.male()`, `.voice("nova")`; `.instructions("Speak with warm enthusiasm.")`. Providers `openai`,
`gemini`, `eleven`, `OpenAiCompatible`; `.provider(..)`, `ai::failover(["openai", "eleven"])`,
`.provider_option("eleven", "output_format", json!("mp3_44100_128"))`. OpenAI/ElevenLabs return
MP3; Gemini returns PCM wrapped as WAV. Store with `.store(..)` / `.store_as(..).disk(..)`.

## Transcriptions

`ai::transcribe(Attachment::from_storage("recordings/call.mp3")).language("en").timeout(60.seconds()).await?`
→ `transcript.text`, `usage` (`audio_seconds`), `provider`, `model`. From a request:
`input.recording.to_transcription().await?` (prelude trait; also works on `Attachment`).
`.provider(..)`, `.model(..)`, `ai::failover([..])`. Speaker diarization:
`.diarize()` → `transcript.segments` of `TranscriptionSegment` (`start_seconds`, `end_seconds`,
`speaker`, `text`). Gemini (`gemini-3.5-transcribe`) and ElevenLabs (`scribe_v2`) diarize on their
default model; OpenAI needs `.model("gpt-4o-transcribe-diarize")`.

## Embeddings

### Generating

```rust
use laravel::ai;

let response = ai::embed("Napa Valley has great wine.").await?;
// response.embedding, .usage, .provider, .model, .cached

let response = ai::embeddings(["Napa Valley has great wine.", "Laravel is a Rust web framework."])
    .dimensions(1536)
    .provider("openai")
    .model("text-embedding-3-small")
    .await?;
// response.embeddings in input order
```

Prelude traits: `"text".to_embedding()`, `slice.to_embeddings()`. Hints: `.for_document()` /
`.for_query()` (Gemini, Nova); `.purpose(EmbeddingPurpose::Clustering)` (Gemini). Per-request
options: `.provider(OpenAi::with_api_key(..))`, `.timeout(30.seconds())`, `.header("X-Tenant-Id", "acme")`,
`.provider_option("openai", "user", json!("user-42"))`. OpenAI-compatible endpoints: configure
`OpenAiCompatible::new(url).embedding_model("..").embedding_dimensions(1024)` (dimensions omitted
from requests when unset). Anthropic has no embeddings endpoint — `AI_EMBEDDINGS_PROVIDER` defaults
to `laravel-cloud` even with `AI_PROVIDER=anthropic`.

### Multimodal

`ai::embed(Attachment::from_storage("vineyard.jpg")).for_document().await?` embeds media
(Laravel Cloud `amazon/nova-2-multimodal-embeddings`, Gemini `gemini-embedding-2`). Mixed batch:
`ai::embeddings(["A vineyard at sunset."]).input(Attachment::from_storage("vineyard.jpg")).input(..)`
returns one vector per item in order. Joint text+media vector (Gemini):
`ai::embed(EmbeddingInput::multimodal("caption", [Attachment::..]))`. Files are read when the
request runs; hashed into the cache key when caching is on. On Laravel Cloud pass attachments from
bytes/path/storage (not URLs), keep audio/video ≤ 30 s, and split batches above 10 MiB.

### Querying embeddings (vector columns)

Store embeddings in a `vector` column on PostgreSQL (`pgvector`) or MariaDB 11.7+; dimensions
must match the model (OpenAI `text-embedding-3-small` = 1536). Migration: `ensure_vector_extension()`
on Postgres, then `table.vector("embedding", 1536).index()`; model field `pub embedding: Vector`
(`laravel::db::Vector`).

With the `ai` feature, pass plain text and Laravel generates (and caches) the embedding:

```rust
db::table("documents")
    .insert(values! { title: "Napa Valley Guide", embedding: db::vector("Napa Valley has great wine.") })
    .await?;

let documents = Document::query()
    .similar_to(Document::embedding, "best wineries in Napa Valley", 0.4)
    .limit(10)
    .get()
    .await?;
```

`similar_to(column, target, min_similarity)` orders closest first (cosine −1..1). Targets can be a
string, an `ai::Embedding`/`EmbeddingResponse`, `db::Vector`, `Vec<f32>`, or `&[f32]`.
`col("embedding").cosine_distance(target)` (string or vector) is an expression to select, filter,
and order by; Laravel embeds the search term once even when used three times. `db::vector(string)`
on insert embeds automatically. Without the `ai` feature pass a vector.

### Similarity search tool

`tools::similarity_search(Document::embedding).min_similarity(0.5).limit(10).query(|q| q.filter(Document::published.eq(true))).description("..")`
returns matching records with the vector column stripped. `tools::similarity_search_using("search_docs", "description", |query| async move { Document::query().filter(..).similar_to(..).limit(5).pluck(Document::title).await })`
picks the returned fields.

### Caching and batching

Global cache: `AI_EMBEDDINGS_CACHE=true`, `AI_EMBEDDINGS_CACHE_STORE=redis`,
`AI_EMBEDDINGS_CACHE_INDIVIDUALLY=true` (default) — 30-day TTL, keyed by provider, model,
dimensions, purpose, provider options, and content (headers excluded); batch hits load in one
round trip. Per call: `.cache()`, `.cache_for(1.hour()).cache_store("redis")`, `.without_cache()`.

Large batches split automatically by provider limit (96 Laravel Cloud, 100 Gemini, 2048 OpenAI).
`.batch(256).concurrency(4)` sends parallel chunks in original order; identical inputs are
deduplicated (`.deduplicate(false)` to disable). `.stream()` yields `EmbeddingBatch { offset,
embeddings }` as each chunk finishes (concurrent chunks may arrive out of order — use `offset`).
`Embedding`, `EmbeddingResponse`, `EmbeddingsResponse` are `Serialize`/`Deserialize`, so they can
be returned from durable workflow steps.

## Classification

Providers: `laravel-cloud` (`cloudflare/clef-2`, default), `typesafe` (`jev-1.14.0`), `gemini`
(`gemini-decision-2`). Input can be text, a `serde_json::Value`, an `UploadedFile`/`Attachment`,
or text plus `.context(&value)` and `.attach(..)`.

| Call | Returns |
|---|---|
| `ai::classify(&text).decide("Is this spam?")` | `ClassificationResponse<BooleanAnswer>`: `probability`, `is_true()`, `is_false()`, `is_true_above(t)`, `is_false_above(t)`, `is_confident(t)` |
| `text.decide("..").threshold(0.85).await?` (prelude) | plain `bool`; `.if_true(..)` / `.if_false(..)` add criteria, `.answer()` for the full `BooleanAnswer` |
| `ai::classify(&text).choose("Which team?", ["billing", "shipping", "technical"])` | `ChoiceAnswer<String>`: `choice`, `probability`, `confidence`, `is_confident(t)`, `probability_of(key)` |
| `["a","b"].decide("Which?", &text).await?` (prelude) | winning item; `.by(|d| &d.name).describe(|d| &d.description)` for structs; `.threshold(0.8)` → `Option<..>`; `.answer()` for `ChoiceAnswer` |
| `ai::classify(&text).rate("How clear?", ["Unclear", "Adequate", "Crystal clear"])` | `ScoreAnswer`: `score` (probability-weighted position), `normalized()` 0..1, `top_level()`, `top_label()`, `meets_normalized(t)`; pass `5usize` for levels `"1"`..`"5"` |
| `.boolean("is_urgent", "..").choice("department", "..", [(key, desc)]).score("frustration", "..", [..])` | multi-question `ClassificationResponse`; read with `.boolean(key)?`, `.choice(key)?`, `.score(key)?` |

Dynamic questions: `.questions(iter_of_(key, Question))` with `BooleanQuestion`, `ChoiceQuestion`,
`ScoreQuestion`.

Typed structs: derive `ai::Choice` on an enum and `ai::Classify` on a struct; each field's doc
comment (or `#[ask("..")]`) is its question, `#[classify(threshold = 0.8)]`,
`#[classify(levels = [..])]`, `#[classify(key = "..")]`,
`#[classify(true_description = "..", false_description = "..")]`, `#[choice(rename = "..")]`.
Call `TicketTriage::classify(&text).await?` (or `ai::classify_as::<TicketTriage>(&text)`); enum
variant names become snake_case wire keys. A bare enum field keeps just the winning variant.
`Department::decide("question", &text)` asks one choice question without a wrapper struct
(`.threshold(0.8)` → `Option<Department>`).

Providers/options: `.provider(..)`, `.model(..)`, `ai::failover([..])`, `.timeout(5.seconds())`,
runtime `TypeSafe::with_api_key(..)`. Clef 2 and Jev accept up to 32 images (PNG/JPEG/WebP; Clef
needs text or structured data alongside); Gemini decision models accept images, audio, video, PDF.

## Events and tracing

`laravel::ai::events`: `AgentPrompted`, `StepCompleted`, `StepFailed`, `ToolInvoked`, `ToolFailed`,
`ToolApprovalRequested`, `AgentFailedOver`, `GeneratingImage`/`ImageGenerated`/`ImageFailed`,
`GeneratingAudio`/`AudioGenerated`/`AudioFailed`,
`GeneratingTranscription`/`TranscriptionGenerated`/`TranscriptionFailed`,
`GeneratingEmbeddings`/`EmbeddingsGenerated`/`EmbeddingsFailed`,
`Classifying`/`Classified`/`ClassificationFailed`. Tracing spans: `ai.prompt`, `ai.step`,
`ai.tool`, `laravel.ai.image`, `laravel.ai.audio`, `laravel.ai.transcribe`, `ai.embed`,
`laravel.ai.classify` with `gen_ai.*` attributes (export via the `opentelemetry` feature).

## Testing

Every fake returns a guard that stays active until dropped.

### Agents

```rust
use laravel::ai::Agent;
use laravel::testing::prelude::*;

let fake = SupportAgent::fake()
    .reply("Your subscription renews on the 1st of each month.")
    .prevent_stray_prompts();

app.post("/support/ask").json(json!({ "question": ".." })).await.assert_ok();

fake.assert_prompted(|prompt| prompt.text().contains("subscription"));
fake.assert_prompted_times(1);
```

`.reply_with(|prompt| ..)` computes a reply dynamically; `.prevent_stray_prompts()` fails any
unscripted prompt; `fake.assert_not_prompted()`.

Multi-step tool runs — `.script([..])` of `Reply`s: `Reply::call("lookup_order", json!({ "order_id": 42 }))`
(runs the real tool), `Reply::calls(vec![(name, args), ..])` (parallel), `Reply::text("..")`,
`Reply::output(value)` (structured). Assert with `fake.assert_tool_called("lookup_order")`.

All agents in one fake: `ai::fake().reply::<SupportAgent>("..").script::<BillingSpecialist>([..])`
and `fake.assert_prompted::<SupportAgent>(..)`, `fake.assert_nothing_prompted()`.

### Other capabilities

| Fake | Intercepts | Notable assertions / replies |
|---|---|---|
| `ai::fake_images()` | `ai::image` | default 1×1 PNG; `assert_generated(|req| req.contains(..) && req.is_landscape())`, `assert_generated_times`, `assert_not_generated`, `assert_nothing_generated`; `.reply(bytes)`, `.reply_images(..)`, `.reply_with(..)`, `.prevent_stray_images()`; `RecordedImage` exposes `prompt`, `size`, `quality`, `attachments`, `mask`, `provider`, `model` |
| `ai::fake_audio()` | `ai::audio` | default `audio/mpeg` bytes; `RecordedAudio` (`text`, `voice`, `instructions`, `provider`, `model`, `contains`, `is_female`, `is_male`); `.reply(..)`, `.reply_with_mime(..)`, `.reply_with(..)`, `.prevent_stray_audio()` |
| `ai::fake_transcriptions()` | `ai::transcribe` | placeholder text; `RecordedTranscription` (`audio`, `language`, `diarized`/`is_diarized()`, `provider`, `model`); `.reply(..)`, `.reply_segments(text, [TranscriptionSegment::new(text, speaker, start, end)])`, `.reply_with(..)`, `.prevent_stray_transcriptions()` |
| `ai::fake_embeddings()` | `ai::embed`, `ai::embeddings`, `similar_to` | deterministic vectors of the requested dimensions + in-memory cache; `RecordedEmbedding` (`inputs`, `dimensions`, `purpose`, `provider`, `model`, `contains`, `texts`); `assert_generated`, `assert_generated_times`, `assert_not_generated`, `assert_nothing_generated` |
| `ai::fake_classification()` | classification calls | single question: `.reply(true)` / `0.9` / `"shipping"` / `("shipping", 0.4)` / enum variant, or `.reply_with(|req| ..)`; multi-question: `ClassificationReply::new().boolean("is_urgent", 0.94).choice("department", "shipping", 0.91).score("frustration", 1.85, [0.05, 0.10, 0.85])`, `.prevent_stray_classifications()`; `RecordedClassification` (`input`, `questions`, `provider`, `model`, `contains`, `has_question`, `question`); `assert_classified`, `assert_classified_times`, `assert_nothing_classified` |

Guides: <https://laravel.com/rust/docs/ai>
