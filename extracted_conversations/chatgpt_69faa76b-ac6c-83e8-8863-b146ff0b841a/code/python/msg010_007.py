import sys, socket, json

SOCK = "/tmp/agentd.sock"

agent = sys.argv[1]
message = sys.stdin.read()

req = {
    "type": "message",
    "agent": agent,
    "message": message
}

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(SOCK)
s.send(json.dumps(req).encode())

res = json.loads(s.recv(65536).decode())
print(res["reply"])
