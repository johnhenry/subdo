# Path 2 — A2A inbound, over a Unix-domain socket

> *"A2A is JSON-RPC over HTTP" — but the JSON-RPC part is the contract;
> the HTTP part is just a transport choice. For local agent-to-agent
> communication, a Unix socket is strictly better than HTTP.*

This directory contains the bits to expose your `subdo` agents as A2A
servers — **without standing up a long-running daemon**. systemd's
socket activation does the listening; a per-connection Python script
(`bin/agent-a2a-handler`) does the dispatching.

## What you get

```
external A2A client                    local A2A peer agent
       │                                       │
       ▼                                       ▼
   nginx/caddy                           direct socket connection
       │ proxy_pass                            │
       │ to unix:                              │
       └──────────────► /run/agent/alice.sock ◄┘
                              │
                              │ kernel listens; systemd accepts; per-conn:
                              ▼
                        agent-a2a@alice.service
                              │ (one instance per request, dies after)
                              ▼
                        agent-a2a-handler alice
                              │
                              ▼ (reads JSON-RPC from stdin)
                        subdo agent_alice agent-think
                              │
                              ▼
                        ~agent_alice/bin/agent-think
                              │
                              ▼
                        whichever cognition backend
                        (agent-think-pu / agent-think-pi / agent-think-claude / ...)
```

There is no daemon. The handler process exists for the duration of one
request. The kernel holds the listening socket between requests.

## Why a Unix socket and not HTTP

For *local* A2A on one host:

| | HTTP (path 2.HTTP) | Unix socket (this) |
|---|---|---|
| Auth | OAuth2 / API key / mTLS | filesystem perms (`chmod 660`) |
| TLS | required for HTTPS | not needed |
| Port allocation | yes | no |
| Firewall config | yes | no |
| HTTP parsing | yes | no |
| Daemon required | yes (for SSE / long sessions) | no (per-connection invocation) |
| Cross-host | works | doesn't (by design) |

The Unix-socket form is **architecturally aligned with `subdo`**:
agents are invoked, not running ([DECISIONS D5](../../docs/DECISIONS.md)).
The HTTP form requires a daemon, which we've explicitly deferred
([D9, D20](../../docs/DECISIONS.md)).

For *cross-host* A2A you need HTTP. Put nginx / caddy / socat in front
of the Unix socket (see § "Exposing as HTTP" below) and let it
terminate the HTTP envelope before forwarding the JSON-RPC body to the
socket. The handler doesn't change.

## Install

```bash
# 1. Install the handler
sudo install -m 0755 bin/agent-a2a-handler /usr/local/bin/

# 2. Install the systemd templates
sudo install -m 0644 examples/a2a/agent-a2a@.socket  /etc/systemd/system/
sudo install -m 0644 examples/a2a/agent-a2a@.service /etc/systemd/system/
sudo systemctl daemon-reload

# 3. Make sure the 'agents' group exists (for socket group ownership)
sudo getent group agents >/dev/null || sudo groupadd --system agents

# 4. Enable per agent
sudo systemctl enable --now agent-a2a@alice.socket
sudo systemctl enable --now agent-a2a@bob.socket

# 5. Verify
ls -la /run/agent/
# srw-rw---- 1 agent_alice agents  /run/agent/alice.sock
# srw-rw---- 1 agent_bob   agents  /run/agent/bob.sock

# 6. Test from a peer agent (or directly from the operator):
echo '{"jsonrpc":"2.0","id":1,"method":"message/send",
       "params":{"message":{"role":"user","messageId":"m1",
                            "parts":[{"type":"text","text":"hello"}]}}}' \
  | sudo -u agent_bob socat - UNIX-CONNECT:/run/agent/alice.sock
```

## Permissions model

- **Socket owner**: `agent_<bare>` (the agent itself owns its inbound socket)
- **Socket group**: `agents` (peer agents in the same trust domain)
- **Socket mode**: `0660` (owner + group: rw; world: nothing)

To let agent_bob talk to agent_alice's socket, both must be in `agents`:

```bash
sudo usermod -aG agents agent_bob
```

The handler runs as `agent_alice` (the owner of the socket). Its
internal `subdo agent_alice agent-think` will need sudoers permission for
the *handler's* identity to subdo into alice — by default that's alice
itself, which sudo always permits.

If you want a separate "bridge" identity (so the handler runs as
`a2a-bridge` rather than as the agent), edit `User=` in the .service
file and adjust sudoers accordingly.

## What's NOT supported

The handler intentionally doesn't implement the full A2A spec.
Specifically:

- **No `message/stream`** (no SSE — that needs a daemon holding the
  HTTP connection open across many writes; we don't have one)
- **No `tasks/*`** (no task lifecycle state — that needs persistent
  state across connections, which would also need a daemon)
- **No `tasks/resubscribe`** (same reason)
- **No push-notification config CRUD** (we have no place to call back
  *to*; there's no daemon to register callbacks against)

What this means in practice: you get **synchronous `message/send`
only**. If a remote A2A client sends `tasks/get` or `message/stream`,
they get a polite JSON-RPC error code -32601 ("method not found / not
supported in this lightweight handler") with a description of why.

That's most of A2A's value for our use case. If you need streaming or
the task state machine, you've outgrown this section and want a real
A2A server (and probably a real `agentd`).

## Exposing as HTTP (for cross-host A2A clients)

The Unix-socket form is local-only. To accept external HTTP A2A
clients, put a reverse proxy in front:

### nginx

```nginx
# /etc/nginx/sites-available/agents.example.com
server {
    listen 443 ssl http2;
    server_name agents.example.com;

    # ... your TLS / auth config here ...

    location ~ ^/agents/(?<agent>[a-z][a-z0-9_-]+)/a2a$ {
        # Strict allowlist of agent names (no traversal).
        if ($agent !~ "^(alice|bob|judge)$") { return 404; }

        proxy_pass http://unix:/run/agent/$agent.sock;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
    }

    # Serve the agent cards generated by `agent-card --publish`.
    location ~ ^/agents/(?<agent>[a-z][a-z0-9_-]+)/.well-known/agent-card.json$ {
        root /var/www/a2a;
        try_files /$agent/.well-known/agent-card.json =404;
    }
}
```

Important: nginx's `proxy_pass` to a Unix socket sends the HTTP
request body to the socket as-is. Our handler reads the body (one
JSON-RPC document) and writes the response. It doesn't generate HTTP
headers — nginx synthesises minimal HTTP/1.0 around it. This is the
same pattern as fcgiwrap / uwsgi.

### socat (one-line bridge)

For development or when you don't want nginx:

```bash
# Listen on TCP 8080, forward to /run/agent/alice.sock
socat TCP-LISTEN:8080,reuseaddr,fork UNIX-CONNECT:/run/agent/alice.sock
```

That's not HTTP — it's plain TCP forwarding the JSON-RPC body. Useful
for local testing with `curl --unix-socket` or bare TCP clients.

## Security considerations

1. **Filesystem perms are the auth scheme.** A 0660 socket owned by
   alice and group `agents` means only root + alice + agents-group
   members can connect. Add an HTTP layer on top *only* if you need
   external access; don't make the socket world-writable.

2. **The handler runs as the agent's UID.** Anything an agent can do
   (write to its own home, run its own ~/bin tools), the handler can
   do. The blast radius is the same as a `subdo agent_alice agent-think`
   call from any operator who has sudoers.

3. **Always combine with `subdo-pause` for a kill switch.** If you
   notice an agent is being abused via its A2A socket,
   `sudo subdo-pause agent_alice --reason "..."` revokes the sudoers
   grant; the handler's internal `subdo` call will fail and return a
   policy-denied error. Existing in-flight handlers complete their
   current request and exit; new handlers fail fast.

4. **Audit:** systemd logs every per-connection service start/stop in
   journald. `journalctl -u 'agent-a2a@*' --since "1 hour ago"` shows
   every accepted connection. Add `examples/22_audit_wrap.sh` for
   structured per-call audit on top.

## Trade-offs (why this is path 2 done minimally)

We deliberately stopped short of:

- A real session-aware daemon (would compromise D5 + D9)
- Streaming (SSE needs a daemon to hold the connection)
- Task state machine across requests (needs shared storage; not justified yet)
- gRPC binding (HTTP/2 multiplexing also needs a daemon)

If you find yourself needing those, you've outgrown this layer. See
[GUIDE.md § 12](../../docs/GUIDE.md#12-when-to-graduate-to-agentd)
for the indicators and what comes next.
