import os, json, socket

SOCK = "/tmp/agentd.sock"
AGENT_DIR = "/home/agents"

def load_agent(name):
    base = os.path.join(AGENT_DIR, name)
    with open(os.path.join(base, "prompt.txt")) as f:
        prompt = f.read()
    with open(os.path.join(base, "plan.txt")) as f:
        plan = f.read()
    return {"prompt": prompt, "plan": plan}

def call_llm(prompt, message):
    # Replace with real API
    return f"[LLM response to: {message[:50]}...]"

def handle(req):
    if req["type"] == "message":
        agent = load_agent(req["agent"])
        reply = call_llm(agent["prompt"], req["message"])
        return {"ok": True, "reply": reply}

    if req["type"] == "finger":
        agent = load_agent(req["agent"])
        return {
            "ok": True,
            "plan": agent["plan"],
            "status": "idle"
        }

def main():
    if os.path.exists(SOCK):
        os.remove(SOCK)

    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.bind(SOCK)
    s.listen()

    while True:
        conn, _ = s.accept()
        data = conn.recv(65536)
        req = json.loads(data.decode())
        res = handle(req)
        conn.send(json.dumps(res).encode())
        conn.close()

main()
