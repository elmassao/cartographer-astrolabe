# Astrolabe: LLM models for other server plugins (exports) and for agents
# (read-only tools), from four kinds of endpoint:
#
# - ollama: an Ollama API (generate, chat, embed, model list);
# - responses: an OpenAI Responses API endpoint (generate, chat), for example a
#   local adapter in front of a subscription's Codex models;
# - anthropic: the Claude Messages API (generate, chat);
# - completions: an OpenAI chat completions API (generate, chat), for example
#   Gemini's compatible endpoint.
#
# Where the models live is the operator's choice: the base URL settings, plus
# the pin's allow_hosts for any host other than the conventional
# ollama.internal and openai.internal. The script reads no KB and writes
# nothing: every export and tool is registered writes=False.

_MAX_ERROR_TEXT = 400
_MAX_EMBED_INPUTS = 32
_ANTHROPIC_VERSION = "2026-10-21"
# The Messages API requires max_tokens: this one applies when the caller sets none.
_ANTHROPIC_MAX_TOKENS = 16000

def _clip(text):
    if len(text) <= _MAX_ERROR_TEXT:
        return text
    return text[:_MAX_ERROR_TEXT] + "..."

def _url(setting_value, setting_name):
    if not setting_value:
        fail("astrolabe: the %s setting is empty" % setting_name)
    return setting_value.rstrip("/")

def _headers(env_name, accept):
    headers = {"Accept": accept, "Content-Type": "application/json"}
    auth = env.get(env_name)
    if auth:
        headers["Authorization"] = auth
    return headers

def _timeout(params):
    t = params.get("timeout")
    if t != None:
        return t  # the schema bounds it
    t = settings.request_timeout
    if t < 1 or t > 3600:
        fail("astrolabe: request_timeout must be between 1 and 3600 seconds, not %d" % t)
    return t

def _post_or_get(method, url, headers, payload, params):
    body = ""
    if payload != None:
        body = json.encode(payload)
    resp = http.request(method, url, headers = headers, body = body, timeout = _timeout(params))
    if resp["status"] < 200 or resp["status"] >= 300:
        fail("astrolabe: %s %s answered %d: %s" % (method, url, resp["status"], _clip(resp["body"])))
    return resp["body"]

def _list(value):
    names = []
    for part in value.split(","):
        name = part.strip()
        if name and name not in names:
            names.append(name)
    return names

# --- model routing ----------------------------------------------------------

def _ollama_offered():
    # Empty means every model of the Ollama endpoint.
    return _list(settings.models)

def _responses_offered():
    # Empty means the responses endpoint is not used.
    return _list(settings.responses_models)

def _anthropic_offered():
    # Empty means the Claude API is not used.
    return _list(settings.anthropic_models)

def _completions_offered():
    # Empty means the chat completions endpoint is not used.
    return _list(settings.completions_models)

def _remote_backends():
    # The backends whose models are only those the operator lists.
    return [
        ("responses", _responses_offered()),
        ("anthropic", _anthropic_offered()),
        ("completions", _completions_offered()),
    ]

def _remote_backend(model):
    for backend, offered in _remote_backends():
        if model in offered:
            return backend
    return None

def _all_offered():
    names = _ollama_offered()
    for _, offered in _remote_backends():
        names = names + offered
    return names

def _destination(model):
    # Declared by the operator, never guessed from the address: an adapter on
    # this machine can forward the text elsewhere. Not listed means cloud, so a
    # forgotten entry warns too much, never too little.
    return "local" if model in _list(settings.local_models) else "cloud"

def _chat_default():
    if settings.default_model:
        return settings.default_model
    offered = _ollama_offered()
    if offered:
        return offered[0]
    return ""

def _route(params):
    """Returns (backend, model) for generate and chat."""
    model = params.get("model") or _chat_default()
    if not model:
        fail("astrolabe: name a model, or set the default_model setting")
    remote = _remote_backend(model)
    if remote:
        return (remote, model)
    offered = _ollama_offered()
    if offered and model not in offered:
        fail("astrolabe: model %r is not offered; offered: %s" % (model, ", ".join(_all_offered())))
    return ("ollama", model)

def _embed_model(params):
    model = params.get("model") or settings.embed_model
    if not model:
        fail("astrolabe: name a model, or set the embed_model setting")
    remote = _remote_backend(model)
    if remote:
        fail("astrolabe: model %r is a %s model; embed works on Ollama models only" % (model, remote))
    offered = _ollama_offered()
    if offered and model not in offered:
        fail("astrolabe: model %r is not offered; offered: %s" % (model, ", ".join(offered)))
    return model

# --- ollama backend ---------------------------------------------------------

def _ollama(method, path, params, payload = None):
    url = _url(settings.base_url, "base_url") + path
    text = _post_or_get(method, url, _headers("ASTROLABE_AUTHORIZATION", "application/json"), payload, params)
    if not text:
        return {}
    return json.decode(text)

def _ollama_usage(out):
    return {
        "prompt_tokens": out.get("prompt_eval_count", 0),
        "output_tokens": out.get("eval_count", 0),
        "total_ms": out.get("total_duration", 0) // 1000000,
    }

def _ollama_extra(payload, params, keys):
    for key in keys:
        if params.get(key) != None:
            payload[key] = params[key]
    if params.get("max_output_tokens") != None:
        options = dict(params.get("options") or {})
        options["num_predict"] = params["max_output_tokens"]
        payload["options"] = options
    return payload

def _ollama_generate(model, params):
    payload = {"model": model, "prompt": params["prompt"], "stream": False}
    out = _ollama("POST", "/api/generate", params, _ollama_extra(payload, params, ("system", "format", "options", "keep_alive", "think")))
    return {
        "model": out.get("model", model),
        "backend": "ollama",
        "response": out.get("response", ""),
        "thinking": out.get("thinking", ""),
        "done_reason": out.get("done_reason", ""),
        "usage": _ollama_usage(out),
    }

def _ollama_chat(model, params):
    messages = list(params["messages"])
    if params.get("system") != None:
        messages = [{"role": "system", "content": params["system"]}] + messages
    payload = {"model": model, "messages": messages, "stream": False}
    out = _ollama("POST", "/api/chat", params, _ollama_extra(payload, params, ("format", "options", "keep_alive", "think")))
    message = out.get("message", {})
    return {
        "model": out.get("model", model),
        "backend": "ollama",
        "message": {"role": message.get("role", "assistant"), "content": message.get("content", "")},
        "thinking": message.get("thinking", ""),
        "done_reason": out.get("done_reason", ""),
        "usage": _ollama_usage(out),
    }

# --- responses backend ------------------------------------------------------

def _effort(think):
    # think false asks for the least reasoning the model accepts; true leaves
    # the model's default; a string is passed as the effort itself.
    if think == None or think == True:
        return None
    if think == False:
        return "low"
    return think

def _responses_text_format(fmt):
    if fmt == None:
        return None
    if fmt == "json":
        return {"format": {"type": "json_object"}}
    if type(fmt) == "dict":
        return {"format": {"type": "json_schema", "name": "answer", "schema": fmt, "strict": False}}
    fail("astrolabe: format must be \"json\" or a JSON schema object")

def _responses_result(r):
    text = []
    thinking = []
    for item in r.get("output") or []:
        if item.get("type") == "message":
            for part in item.get("content") or []:
                if part.get("type") == "output_text":
                    text.append(part.get("text", ""))
        elif item.get("type") == "reasoning":
            for part in item.get("summary") or []:
                thinking.append(part.get("text", ""))
    usage = r.get("usage") or {}
    status = r.get("status", "")
    done = "stop"
    if status != "completed":
        done = (r.get("incomplete_details") or {}).get("reason") or status
    total_ms = 0
    if r.get("created_at") != None and r.get("completed_at") != None:
        total_ms = (r["completed_at"] - r["created_at"]) * 1000
    return {
        "model": r.get("model", ""),
        "text": "".join(text),
        "thinking": "\n".join(thinking),
        "done_reason": done,
        "usage": {
            "prompt_tokens": usage.get("input_tokens", 0),
            "output_tokens": usage.get("output_tokens", 0),
            "total_ms": total_ms,
        },
    }

def _responses_parse(body):
    if body.lstrip().startswith("{"):
        return _responses_result(json.decode(body))
    final = None
    for raw in body.split("\n"):
        line = raw.rstrip("\r")
        if not line.startswith("data: "):
            continue
        if not ('"response.completed"' in line or '"response.incomplete"' in line or '"response.failed"' in line or '"error"' in line):
            continue
        event = json.decode(line[6:])
        kind = event.get("type", "")
        if kind == "error":
            fail("astrolabe: the responses endpoint sent an error: %s" % _clip(json.encode(event)))
        if kind == "response.failed":
            fail("astrolabe: the response failed: %s" % _clip(json.encode((event.get("response") or {}).get("error"))))
        if kind in ("response.completed", "response.incomplete"):
            final = event.get("response") or {}
    if final == None:
        fail("astrolabe: the responses stream ended without a final response")
    return _responses_result(final)

def _responses(model, instructions, items, params):
    payload = {
        "model": model,
        "instructions": instructions or settings.responses_instructions,
        "input": items,
        "stream": True,
        "store": False,
    }
    effort = _effort(params.get("think"))
    if effort != None:
        payload["reasoning"] = {"effort": effort}
    text_format = _responses_text_format(params.get("format"))
    if text_format != None:
        payload["text"] = text_format
    if params.get("max_output_tokens") != None:
        payload["max_output_tokens"] = params["max_output_tokens"]
    url = _url(settings.responses_base_url, "responses_base_url") + "/responses"
    body = _post_or_get("POST", url, _headers("ASTROLABE_RESPONSES_AUTHORIZATION", "text/event-stream, application/json"), payload, params)
    return _responses_parse(body)

def _user_item(text):
    return {"role": "user", "content": [{"type": "input_text", "text": text}]}

def _responses_generate(model, params):
    out = _responses(model, params.get("system"), [_user_item(params["prompt"])], params)
    return {
        "model": out["model"] or model,
        "backend": "responses",
        "response": out["text"],
        "thinking": out["thinking"],
        "done_reason": out["done_reason"],
        "usage": out["usage"],
    }

def _responses_chat(model, params):
    system = []
    if params.get("system") != None:
        system.append(params["system"])
    items = []
    for m in params["messages"]:
        if m["role"] == "system":
            system.append(m["content"])
        elif m["role"] == "user":
            items.append(_user_item(m["content"]))
        else:
            items.append({"role": "assistant", "content": [{"type": "output_text", "text": m["content"]}]})
    if not items:
        fail("astrolabe: chat needs at least one user or assistant message")
    out = _responses(model, "\n\n".join(system), items, params)
    return {
        "model": out["model"] or model,
        "backend": "responses",
        "message": {"role": "assistant", "content": out["text"]},
        "thinking": out["thinking"],
        "done_reason": out["done_reason"],
        "usage": out["usage"],
    }

# --- anthropic backend ------------------------------------------------------

# Schema keywords the Messages API refuses. They only narrow the answer, so
# dropping them keeps the schema's shape; the caller checks what it needs.
_ANTHROPIC_DROPPED = ("minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf", "maxItems", "uniqueItems")

def _anthropic_schema(schema):
    """A copy of the schema in the subset the Messages API accepts."""
    out = json.decode(json.encode(schema))
    todo = [out]
    for _ in range(10000):
        if not todo:
            break
        node = todo.pop()
        if type(node) != "dict":
            continue
        for key in _ANTHROPIC_DROPPED:
            node.pop(key, None)
        if (node.get("minItems") or 0) > 1:
            node["minItems"] = 1
        if node.get("type") == "object" or "properties" in node:
            node["additionalProperties"] = False
        for key in ("properties", "$defs", "definitions"):
            if type(node.get(key)) == "dict":
                todo.extend(node[key].values())
        for key in ("anyOf", "allOf"):
            if type(node.get(key)) == "list":
                todo.extend(node[key])
        todo.append(node.get("items"))
    return out

def _anthropic(model, system, messages, params):
    headers = {
        "Accept": "application/json",
        "Content-Type": "application/json",
        "anthropic-version": _ANTHROPIC_VERSION,
    }
    key = env.get("ASTROLABE_ANTHROPIC_API_KEY")
    if not key:
        fail("astrolabe: ASTROLABE_ANTHROPIC_API_KEY is not set in the server's environment")
    headers["x-api-key"] = key
    payload = {
        "model": model,
        "max_tokens": params.get("max_output_tokens") or _ANTHROPIC_MAX_TOKENS,
        "messages": messages,
    }
    output = {}
    # Several Claude models refuse to turn thinking off, so think false asks for
    # low effort, which every model from 4.6 on accepts.
    effort = _effort(params.get("think"))
    if effort != None:
        output["effort"] = effort
    fmt = params.get("format")
    if fmt == "json":
        # There is no schema-less JSON mode.
        system = ((system or "") + "\n\nAnswer with one JSON object and nothing else.").strip()
    elif type(fmt) == "dict":
        output["format"] = {"type": "json_schema", "schema": _anthropic_schema(fmt)}
    elif fmt != None:
        fail("astrolabe: format must be \"json\" or a JSON schema object")
    if output:
        payload["output_config"] = output
    if system:
        payload["system"] = system
    url = _url(settings.anthropic_base_url, "anthropic_base_url") + "/v1/messages"
    r = json.decode(_post_or_get("POST", url, headers, payload, params))
    reason = r.get("stop_reason") or ""
    if reason == "refusal":
        fail("astrolabe: %s declined the request (refusal, category %s)" % (model, (r.get("stop_details") or {}).get("category")))
    text = []
    thinking = []
    for part in r.get("content") or []:
        if part.get("type") == "text":
            text.append(part.get("text", ""))
        elif part.get("type") == "thinking" and part.get("thinking"):
            thinking.append(part["thinking"])
    if reason == "schema_enforcement_failed":
        text = []  # it does not follow the schema: not to be used
    elif type(fmt) == "dict":
        text = text[-1:]
    usage = r.get("usage") or {}
    return {
        "model": r.get("model") or model,
        "text": "".join(text),
        "thinking": "\n".join(thinking),
        "done_reason": {"end_turn": "stop", "stop_sequence": "stop", "max_tokens": "length"}.get(reason, reason),
        "usage": {
            "prompt_tokens": usage.get("input_tokens") or 0,
            "output_tokens": usage.get("output_tokens") or 0,
            "total_ms": 0,  # not reported
        },
    }

# --- completions backend ----------------------------------------------------

def _completions(model, system, messages, params):
    if system:
        messages = [{"role": "system", "content": system}] + messages
    payload = {"model": model, "messages": messages, "stream": False}
    if params.get("max_output_tokens") != None:
        payload["max_tokens"] = params["max_output_tokens"]
    effort = _effort(params.get("think"))
    if effort != None:
        payload["reasoning_effort"] = effort
    fmt = params.get("format")
    if fmt == "json":
        payload["response_format"] = {"type": "json_object"}
    elif type(fmt) == "dict":
        payload["response_format"] = {"type": "json_schema", "json_schema": {"name": "answer", "schema": fmt}}
    elif fmt != None:
        fail("astrolabe: format must be \"json\" or a JSON schema object")
    url = _url(settings.completions_base_url, "completions_base_url") + "/chat/completions"
    r = json.decode(_post_or_get("POST", url, _headers("ASTROLABE_COMPLETIONS_AUTHORIZATION", "application/json"), payload, params))
    choices = r.get("choices") or []
    if not choices:
        fail("astrolabe: the completions endpoint sent no choice: %s" % _clip(json.encode(r)))
    message = choices[0].get("message") or {}
    usage = r.get("usage") or {}
    return {
        "model": r.get("model") or model,
        "text": message.get("content") or "",
        "thinking": message.get("reasoning_content") or "",
        "done_reason": choices[0].get("finish_reason") or "",
        "usage": {
            "prompt_tokens": usage.get("prompt_tokens") or 0,
            "output_tokens": usage.get("completion_tokens") or 0,
            "total_ms": 0,  # not reported
        },
    }

# --- both -------------------------------------------------------------------

_MESSAGE_BACKENDS = {"anthropic": _anthropic, "completions": _completions}

def _message_generate(backend, model, params):
    out = _MESSAGE_BACKENDS[backend](model, params.get("system"), [{"role": "user", "content": params["prompt"]}], params)
    return {
        "model": out["model"],
        "backend": backend,
        "response": out["text"],
        "thinking": out["thinking"],
        "done_reason": out["done_reason"],
        "usage": out["usage"],
    }

def _message_chat(backend, model, params):
    system = [params["system"]] if params.get("system") else []
    messages = []
    for m in params["messages"]:
        if m["role"] == "system":
            system.append(m["content"])
        else:
            messages.append({"role": m["role"], "content": m["content"]})
    if not messages:
        fail("astrolabe: chat needs at least one user or assistant message")
    out = _MESSAGE_BACKENDS[backend](model, "\n\n".join(system), messages, params)
    return {
        "model": out["model"],
        "backend": backend,
        "message": {"role": "assistant", "content": out["text"]},
        "thinking": out["thinking"],
        "done_reason": out["done_reason"],
        "usage": out["usage"],
    }

# --- implementations --------------------------------------------------------

def models(params):
    backend = params.get("backend")
    chat_default = _chat_default()
    result = []
    if backend in (None, "ollama"):
        out = _ollama("GET", "/api/tags", params)
        offered = _ollama_offered()
        found = {}
        for m in out.get("models", []):
            details = m.get("details", {})
            name = m.get("name", "")
            found[name] = {
                "name": name,
                "backend": "ollama",
                "available": True,
                "size_bytes": m.get("size", 0),
                "modified_at": m.get("modified_at", ""),
                "family": details.get("family", ""),
                "parameter_size": details.get("parameter_size", ""),
                "quantization": details.get("quantization_level", ""),
            }
        for name in (offered if offered else sorted(found.keys())):
            entry = found.get(name) or {"name": name, "backend": "ollama", "available": False}
            defaults = []
            if name == chat_default:
                defaults += ["generate", "chat"]
            if name == settings.embed_model:
                defaults.append("embed")
            entry["default_for"] = defaults
            entry["destination"] = _destination(name)
            result.append(entry)
    for remote, offered in _remote_backends():
        if backend not in (None, remote):
            continue
        for name in offered:
            # Not checked against the endpoint.
            result.append({
                "name": name,
                "backend": remote,
                "available": None,
                "default_for": ["generate", "chat"] if name == chat_default else [],
                "destination": _destination(name),
            })
    return {"models": result, "restricted": len(_ollama_offered()) > 0}

def generate(params):
    backend, model = _route(params)
    if backend == "responses":
        return _responses_generate(model, params)
    if backend in _MESSAGE_BACKENDS:
        return _message_generate(backend, model, params)
    return _ollama_generate(model, params)

def chat(params):
    backend, model = _route(params)
    if backend == "responses":
        return _responses_chat(model, params)
    if backend in _MESSAGE_BACKENDS:
        return _message_chat(backend, model, params)
    return _ollama_chat(model, params)

def embed(params):
    model = _embed_model(params)
    payload = {"model": model, "input": params["input"]}
    if params.get("keep_alive") != None:
        payload["keep_alive"] = params["keep_alive"]
    out = _ollama("POST", "/api/embed", params, payload)
    embeddings = out.get("embeddings", [])
    return {
        "model": out.get("model", model),
        "embeddings": embeddings,
        "dimensions": len(embeddings[0]) if embeddings else 0,
    }

# --- schemas ----------------------------------------------------------------

_MODEL = {"type": "string", "description": "Model name, one of those the models tool lists. Defaults to the plugin's setting."}
_OPTIONS = {"type": "object", "description": "Ollama models only: options passed through as they are (temperature, num_ctx, num_predict, seed, ...)."}
_FORMAT = {"description": "\"json\", or a JSON schema object the answer must follow."}
_THINK = {"type": ["boolean", "string"], "description": "Reasoning models: false to answer with the least reasoning, true for the model's default, or an effort (low, medium, high). Claude and chat completions models take false as low effort. On Ollama the reasoning comes back in thinking and counts against num_predict."}
_MAX_OUTPUT_TOKENS = {"type": "integer", "minimum": 1, "description": "Tokens the model may write at most, reasoning included. A cut answer has done_reason length (max_output_tokens on responses models)."}
_TIMEOUT = {"type": "integer", "minimum": 1, "maximum": 3600, "description": "Seconds this request may take, instead of the request_timeout setting. The pin's call_timeout still bounds the whole call."}
_KEEP_ALIVE = {"type": "string", "description": "Ollama models only: how long the model stays loaded after the call (e.g. 5m, 0)."}

_MODELS_PARAMS = {
    "type": "object",
    "properties": {
        "backend": {"type": "string", "enum": ["ollama", "responses", "anthropic", "completions"], "description": "List only the models of this backend; omitted lists all."},
    },
}

_GENERATE_PARAMS = {
    "type": "object",
    "properties": {
        "prompt": {"type": "string", "minLength": 1, "description": "The prompt."},
        "model": _MODEL,
        "system": {"type": "string", "description": "System prompt."},
        "format": _FORMAT,
        "options": _OPTIONS,
        "keep_alive": _KEEP_ALIVE,
        "think": _THINK,
        "max_output_tokens": _MAX_OUTPUT_TOKENS,
        "timeout": _TIMEOUT,
    },
    "required": ["prompt"],
}

_CHAT_PARAMS = {
    "type": "object",
    "properties": {
        "messages": {
            "type": "array",
            "minItems": 1,
            "description": "The conversation so far, oldest first.",
            "items": {
                "type": "object",
                "properties": {
                    "role": {"type": "string", "enum": ["system", "user", "assistant"]},
                    "content": {"type": "string"},
                },
                "required": ["role", "content"],
            },
        },
        "model": _MODEL,
        "system": {"type": "string", "description": "System prompt, put before the messages."},
        "format": _FORMAT,
        "options": _OPTIONS,
        "keep_alive": _KEEP_ALIVE,
        "think": _THINK,
        "max_output_tokens": _MAX_OUTPUT_TOKENS,
        "timeout": _TIMEOUT,
    },
    "required": ["messages"],
}

_EMBED_PARAMS = {
    "type": "object",
    "properties": {
        "input": {
            "type": "array",
            "minItems": 1,
            "maxItems": _MAX_EMBED_INPUTS,
            "items": {"type": "string", "minLength": 1},
            "description": "Texts to embed, one vector each, in order.",
        },
        "model": {"type": "string", "description": "Ollama embedding model (e.g. nomic-embed-text). Defaults to the embed_model setting."},
        "keep_alive": _KEEP_ALIVE,
    },
    "required": ["input"],
}

# --- registrations ----------------------------------------------------------

export("models", models, "List the models astrolabe offers, with their backend and destination (local or cloud).", params = _MODELS_PARAMS)
export("generate", generate, "Complete a prompt with a model and return the whole answer.", params = _GENERATE_PARAMS)
export("chat", chat, "Answer the next turn of a conversation with a model.", params = _CHAT_PARAMS)
export("embed", embed, "Return one embedding vector per input text (Ollama models).", params = _EMBED_PARAMS)

tool("models", models, "List the LLM models astrolabe offers with their backend, destination (local or cloud) and defaults.", params = _MODELS_PARAMS)
tool("generate", generate, "Ask an LLM model to complete a prompt; returns the whole answer.", params = _GENERATE_PARAMS)
tool("chat", chat, "Ask an LLM model for the next turn of a conversation.", params = _CHAT_PARAMS)
