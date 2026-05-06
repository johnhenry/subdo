import sys, socket, json

SOCK = "/tmp/agentd.sock"
agent = sys.argv[1]

req = {
    "type": "finger",
    "agent": agent
}

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(SOCK)
s.send(json.dumps(req).encode())

res = json.loads(s.recv(65536).decode())

print(f"Login: {agent}")
print(f"Status: {res['status']}")
print(f"Plan:\n{res['plan']}")
