# Example consumer of astrolabe: reads one concept of the KB the tool is called
# on and asks astrolabe's generate export for a summary. It never names a model
# endpoint: astrolabe owns that, under its own pin.

def _body(page):
    if type(page) == "dict":
        return page.get("body") or page.get("content") or json.encode(page)
    return str(page)

def summarize(params):
    page = kb.call("concept_read", id = params["id"])
    text = _body(page)
    if len(text) > settings.max_chars:
        text = text[:settings.max_chars]
    request = {
        "system": "You summarize knowledge base pages. Answer in the language of the page, in at most five sentences, without preamble.",
        "prompt": text,
        # A summary needs no reasoning pass: answer directly, also on reasoning
        # models (ignored by the others).
        "think": False,
    }
    if params.get("model"):
        request["model"] = params["model"]
    out = plugins.call("astrolabe", "generate", request)
    return {"id": params["id"], "summary": out["response"], "model": out["model"], "usage": out["usage"]}

tool(
    "summarize",
    summarize,
    "Summarize one concept of this KB with a local LLM model (through astrolabe).",
    params = {
        "type": "object",
        "properties": {
            "id": {"type": "string", "description": "Concept ID, e.g. common/some-page"},
            "model": {"type": "string", "description": "Model to use; astrolabe's default_model when omitted"},
        },
        "required": ["id"],
    },
)
