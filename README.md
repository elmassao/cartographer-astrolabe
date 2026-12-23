# Astrolabe

A Cartographer server plugin that serves LLM models from an **Ollama** API and, optionally, an **OpenAI Responses** API
(for example a local adapter in front of a subscription's Codex models), the **Claude** Messages API and an **OpenAI
chat completions** API (for example Gemini's):

- to **other server plugins**, as exports they reach with `plugins.call("astrolabe", <export>, {...})`;
- to **agents**, as read-only MCP tools served by Meridian on the KBs the operator lists.

It needs Cartographer **0.32.0** or later (server scripts, exports). It reads no KB and writes nothing.

## What it offers

| Export | Tool | Does |
|---|---|---|
| `models` | `astrolabe_models` | Lists the endpoint's models (`/api/tags`). |
| `generate` | `astrolabe_generate` | Completes a prompt (`/api/generate`, no streaming). |
| `chat` | `astrolabe_chat` | Answers the next turn of a conversation (`/api/chat`, no streaming). |
| `embed` | — | One vector per input text, at most 32 inputs (`/api/embed`). Not a tool: vectors are for code, not for an agent. |

Arguments (JSON, validated against each export's schema):

- `generate`: `prompt` (required), `model`, `system`, `format` (`"json"` or a JSON schema), `options` (Ollama options such
  as `temperature`, `num_ctx`, `num_predict`, `seed`), `keep_alive`, `think`, `max_output_tokens`, `timeout`.
- `chat`: `messages` (required, `[{role: system|user|assistant, content}]`), `model`, `system`, `format`, `options`,
  `keep_alive`, `think`, `max_output_tokens`, `timeout`.

`max_output_tokens` caps what the model writes, reasoning included, on every backend; on Ollama it replaces
`options.num_predict`. A cut answer has `done_reason` `length` (`max_output_tokens` on the responses backend).
`timeout` is the seconds this one request may take, instead of `request_timeout`.

`think` matters on reasoning models (Qwen 3, GPT-OSS, ...): `false` answers directly, `true` or `low`/`medium`/`high`
reasons first. Left out, the model's own default applies, and a reasoning model can spend all of `num_predict` on
reasoning and return an empty answer. The reasoning comes back in `thinking`, apart from the answer.
- `embed`: `input` (required, list of strings), `model`, `keep_alive`.
- `models`: `backend`, to list one backend only.

Results:

- `generate` → `{model, response, thinking, done_reason, usage: {prompt_tokens, output_tokens, total_ms}}`
- `chat` → `{model, message: {role, content}, thinking, done_reason, usage}`
- `embed` → `{model, embeddings, dimensions}`
- `models` → `{models: [{name, backend, destination, available, default_for, size_bytes, modified_at, family, parameter_size, quantization}],
  restricted}`: with the `models` setting, the offered models in its order (`available: false` for one the endpoint
  does not have); without it, every model of the endpoint. `default_for` names the calls a model is the default of.
  `destination` is `local` for the models in the `local_models` setting and `cloud` for any other: the operator declares
  it, because a local address can belong to an adapter that forwards the text.

An endpoint error (an unknown model, a refused request) is a call error whose message carries the endpoint's status
and answer.

## Using it from another plugin

```yaml
# cartographer-plugin.yaml of the consumer
depends:
  astrolabe: ">=0.1.0 <0.2.0"
components:
  server:
    sdk: {scripts: 1}
```

```python
# server.star of the consumer
out = plugins.call("astrolabe", "generate", {"prompt": text, "system": "Summarize."})
summary = out["response"]
```

The consumer needs no `net` and no `env`: astrolabe runs with its own permissions and its own pin. Both plugins must be
pinned on the same KB (`kbs`), and the **consumer's** pin needs a `call_timeout` long enough for a generation: the
whole chain runs within the deadline of the call that started it, and astrolabe's own `call_timeout` can only shorten
it (the default is 30 s). [`examples/astrolabe-demo`](examples/astrolabe-demo) is a complete consumer: a
tool that summarizes a concept of the KB.

## Four backends

- **ollama**: `generate`, `chat`, `embed` and the model list, from `base_url`. The `models` setting restricts what is
  offered; empty offers every model of the endpoint.
- **responses**: `generate` and `chat` only, from `responses_base_url` (astrolabe posts to `<url>/responses` with
  `stream: true` and `store: false`, and reads the final `response.completed` event). Only the models listed in
  `responses_models` go there; empty turns the backend off. The endpoint has no model list, so `models` reports them
  with `available: null`. `think: false` asks for the `low` reasoning effort, a string is sent as the effort, `format`
  becomes `text.format` (`json_object` or `json_schema`), and `options` and `keep_alive` are ignored. With no system
  prompt, `responses_instructions` is sent, because some endpoints require instructions.

- **anthropic**: `generate` and `chat` on the Claude Messages API, for the models in `anthropic_models` (Claude 4.6 or
  later). `think: false` asks for `low` effort, because several models refuse to turn thinking off. A JSON schema
  `format` becomes `output_config.format`, without the keywords the API refuses (`maxItems`, `minimum`, ...); `"json"` is
  asked for in the system prompt. Without `max_output_tokens` the cap is 16000. A refusal is a call error; an answer that
  breaks the schema comes back empty, with `done_reason` `schema_enforcement_failed`.
- **completions**: `generate` and `chat` on an OpenAI chat completions API, for the models in `completions_models`.
  `think: false` asks for `low` reasoning effort, `format` becomes `response_format`, `max_output_tokens` is sent as
  `max_tokens`.

`options` and `keep_alive` are ignored by every backend but Ollama, and `total_ms` is 0 on these last two, which do not
report it.

A call is routed by its model: a name in `responses_models`, `anthropic_models` or `completions_models` goes to that
endpoint, any other to Ollama. Every
result carries `backend`. The default model (`default_model`, else the first of `models`) can be either.

## Where the models live

The manifest names one host, **`ollama.internal`**, a conventional name and not a real one. The server allows a script
to reach a private address only through a host name the manifest lists (`net_private`), so a plugin meant for anyone
cannot name your machine. Map the name to the machine that runs Ollama, in your DNS or in the server's `/etc/hosts`:

```
192.0.2.10  ollama.internal
```

The responses endpoint has its own conventional name, **`openai.internal`**, mapped the same way (to `127.0.0.1` for an
adapter on the server's own machine) and listed under `allow_private_hosts` too.

Any other endpoint, on a public address and over `https`, goes under the pin's `allow_hosts` (the manifest sets
`operator_hosts: true`), with `base_url` pointing at it.

Ollama listens on plain `http`: the pin must say `allow_insecure_http: true`.

## Operator setup

1. Vendor the plugin into the server's read-only store; the command prints the digest and the lines to pin:

   ```
   cartographer plugin vendor <git-url-or-folder> --to /srv/cartographer/plugins --side server
   ```

2. Pin it in the server config and restart:

   ```yaml
   plugins_dir: /srv/cartographer/plugins
   plugins:
     astrolabe:
       digest: <printed by plugin vendor>
       kbs: [kb-a]                        # the KBs its tools are served on
       allow_private_hosts: [ollama.internal]
       allow_insecure_http: true          # Ollama speaks plain http
       call_timeout: 3m                   # a generation can take minutes
       settings:
         models: "qwen3:8b,llama3.2:latest,nomic-embed-text:latest"   # what astrolabe offers
         default_model: qwen3:8b          # else the first of models
         embed_model: nomic-embed-text
         request_timeout: 170             # seconds, below call_timeout
   ```

   For Claude and Gemini, add their public hosts and models to the same pin:

   ```yaml
       allow_hosts: [api.anthropic.com, generativelanguage.googleapis.com]
       settings:
         anthropic_models: "claude-sonnet-5-6,claude-haiku-5-5"
         completions_models: "<a Gemini model>"
         local_models: "qwen3:8b,llama3.2:latest"   # every other model is reported as cloud
   ```

   Their keys go in the server's environment: `ASTROLABE_ANTHROPIC_API_KEY` holds the bare key,
   `ASTROLABE_COMPLETIONS_AUTHORIZATION` the whole header value (`Bearer <key>`).

3. Optional: if an endpoint asks for credentials, put the whole header value in the server's environment:
   `ASTROLABE_AUTHORIZATION` for Ollama, `ASTROLABE_RESPONSES_AUTHORIZATION` for the responses endpoint
   (`Bearer <token>` or `Basic <base64>`). Never in a setting. A token that expires (an OAuth one) belongs in an adapter
   that refreshes it, not in the environment.

## Settings

| Setting | Default | Meaning |
|---|---|---|
| `base_url` | `http://ollama.internal:11434` | Base URL of the Ollama API, without `/api`. |
| `models` | `""` | Comma-separated models astrolabe offers; a call naming another is refused. Empty: every model of the endpoint. |
| `default_model` | `""` | Model for `generate` and `chat` when the caller names none; empty means the first of `models`. |
| `embed_model` | `""` | Model for `embed` when the caller names none. |
| `responses_base_url` | `http://openai.internal/v1` | Base URL of the Responses API, up to `/v1`. |
| `responses_models` | `""` | Comma-separated models served by the responses endpoint; empty disables it. |
| `responses_instructions` | `You are a helpful assistant.` | Instructions sent when the caller gives no system prompt. |
| `anthropic_base_url` | `https://api.anthropic.com` | Base URL of the Claude API, without `/v1`. |
| `anthropic_models` | `""` | Comma-separated Claude models; empty disables the backend. |
| `completions_base_url` | `https://generativelanguage.googleapis.com/v1beta/openai` | Base URL of the chat completions API. |
| `completions_models` | `""` | Comma-separated models it serves; empty disables the backend. |
| `local_models` | `""` | Comma-separated models reported with `destination: local`; any other is `cloud`. |
| `request_timeout` | `120` | Seconds one request may take (1 to 3600). The pin's `call_timeout` bounds the whole call. |

## Limits

- No streaming: the answer comes back whole, so a generation must finish within `request_timeout` and `call_timeout`
  (at most 5 minutes). Cap long answers with `max_output_tokens`.
- A result is at most 1 MiB, which bounds `embed` (hence the 32 inputs).
- One plugin call runs at a time per server process: a long generation makes other plugin calls wait (`busy`).
- Text only: no images, no tool calling.
- No error handling across backends: Starlark has no `try`, so with the Ollama endpoint down `models` fails unless it
  is called with another `backend`.

## Testing

`cartographer plugin validate .` lists the registrations. An end-to-end check needs a server with the plugin pinned
and an Ollama (or a stub answering `/api/tags`, `/api/generate`, `/api/chat` and `/api/embed`) behind `ollama.internal`.
