# Changelog

## 0.4.0 (unreleased)

- `generate` and `chat` take `max_output_tokens` and `timeout` for one request, on every backend.
- `local_models` setting: `models` reports each model's `destination`, `local` for those listed and `cloud` for any
  other.
- Third backend: the Claude Messages API (`anthropic_base_url`, `anthropic_models`, `ASTROLABE_ANTHROPIC_API_KEY`).
- Fourth backend: an OpenAI chat completions API, Gemini's by default (`completions_base_url`, `completions_models`,
  `ASTROLABE_COMPLETIONS_AUTHORIZATION`).
- `models` accepts the new backends in its `backend` filter.

## 0.3.0 (2026-12-14)

- Second backend: an OpenAI Responses endpoint (`responses_base_url`, `responses_models`, `responses_instructions`).
  The model name chooses the backend; every result reports `backend`.
- `think` accepts a reasoning effort string for the Responses backend; `false` asks for `low`.
- `models` takes an optional `backend` filter; Responses models are listed with `available: null`.

## 0.2.0 (2026-12-14)

- `models` setting: the list of offered models; a model outside it is refused with the list.
- `default_model` and `embed_model` settings; `models` reports `available` and `default_for`.
- `think` parameter and `thinking` field, for reasoning models.

## 0.1.0 (2026-12-12)

- First version: `models`, `generate`, `chat` and `embed` exports for other server plugins, and the read-only tools
  `models`, `generate` and `chat` for agents, on an Ollama endpoint (`ollama.internal` by convention).
- `examples/astrolabe-demo`: a consumer plugin that summarizes a KB page.
