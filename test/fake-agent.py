#!/usr/bin/env python3
"""A fake ACP agent: answers every prompt with the same scripted turn.

Used by the tests, and to look at the package without a real agent. A prompt
with "wait" in it stops while a tool runs; one with "ask" asks for permission.
One with "fail" ends as an API error does: it is said, and fails the turn; with
"at once" too, that is all there is, with "quietly" it is not said, and with
"softly" the turn does not fail.
A prompt added to a waiting turn finishes it. A session that is loaded has three
turns.
"""
import json
import sys
import time

SESSION = "fake-1"
request_id = 1000


def send(**message):
    print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)


def update(update_type, **fields):
    send(method="session/update",
         params={"sessionId": SESSION, "update": {"sessionUpdate": update_type, **fields}})
    time.sleep(0.02)


def tool(id, kind, title, status="completed", **fields):
    update("tool_call", toolCallId=id, kind=kind, title=title, status="pending", **fields)
    update("tool_call_update", toolCallId=id, status=status,
           content=[{"type": "content", "content": {"type": "text", "text": "output"}}])


def say(text):
    for word in text.split(" "):
        update("agent_message_chunk", content={"type": "text", "text": word + " "})


REPLY = """The cookie is saved **after** the redirect, so it never reaches the browser. \
I moved it up in `callback.go`.

## What changed

- The session is saved first
- A test covers the redirect

| File | Change |
|------|--------|
| callback.go | Save first |
| callback_test.go | New test |

```go
if err := session.Save(r, w); err != nil {
    return err
}
```
"""


API_ERROR = "API Error: Can't reach the API server \u2014 check your internet or DNS (ENOTFOUND)"


def turn(prompt, n):
    update("agent_thought_chunk", content={"type": "text", "text": "Look at the callback first."})
    tool(f"{n}-a", "read", "Read auth/callback.go")
    tool(f"{n}-b", "search", "Search session.Save")
    update("plan", entries=[
        {"content": "Find the cause", "status": "completed", "priority": "high"},
        {"content": "Fix the redirect", "status": "in_progress", "priority": "high"},
        {"content": "Add a test", "status": "pending", "priority": "high"}])
    tool(f"{n}-c", "execute", "go test ./auth", status="failed",
         rawInput={"command": "go test ./auth", "description": "Run the auth tests"})
    if "ask" in prompt:
        send(id=request_id, method="session/request_permission", params={
            "sessionId": SESSION,
            "toolCall": {"toolCallId": f"{n}-d", "kind": "edit", "title": "Edit callback.go",
                         "status": "pending"},
            "options": [{"optionId": "yes", "name": "Allow", "kind": "allow_once"},
                        {"optionId": "no", "name": "Reject", "kind": "reject_once"}]})
        return False
    if "wait" in prompt:
        update("tool_call", toolCallId=f"{n}-d", kind="edit", title="Edit callback.go",
               status="in_progress")
        return False
    say(REPLY)
    update("usage_update", used=58000, size=200000)
    return True


def main():
    turns = 0
    waiting = None
    for line in sys.stdin:
        message = json.loads(line)
        method, id = message.get("method"), message.get("id")
        if method == "initialize":
            send(id=id, result={
                "protocolVersion": 1, "agentCapabilities": {"loadSession": True},
                "authMethods": [], "_meta": {"steering": {"supported": True}}})
        elif method == "session/new":
            send(id=id, result={
                "sessionId": SESSION,
                "modes": {"currentModeId": "default",
                          "availableModes": [{"id": "default", "name": "Default"}]},
                "models": {"currentModelId": "big",
                           "availableModels": [{"modelId": "big", "name": "Big 100%"}]}})
        elif method == "session/prompt":
            turns += 1
            prompt = " ".join(b.get("text", "") for b in message["params"]["prompt"])
            if "fail" in prompt:
                if "at once" not in prompt:
                    tool(f"{turns}-a", "read", "Read auth/callback.go")
                if "quietly" not in prompt:
                    update("agent_message_chunk", content={"type": "text", "text": API_ERROR})
                if "softly" in prompt:
                    send(id=id, result={"stopReason": "end_turn"})
                    continue
                send(id=id, error={"code": -32603, "message": "Internal error: " + API_ERROR})
            elif turn(prompt, turns):
                send(id=id, result={"stopReason": "end_turn"})
            else:
                waiting = id
        elif method == "session/load":
            for n, prompt in enumerate(["Old one", "Old two", "Old three"], 1):
                update("user_message_chunk", content={"type": "text", "text": prompt})
                turn(prompt, f"old{n}")
            send(id=id, result={})
        elif method == "_session/steering":
            send(id=id, result={"outcome": "injected"})
            time.sleep(0.2)
            if "just answer" not in line:
                tool(f"{turns}-e", "read", "Read more")
            say("Done.")
            send(id=waiting, result={"stopReason": "end_turn"})
        elif method and id is not None:
            send(id=id, result={})


main()
