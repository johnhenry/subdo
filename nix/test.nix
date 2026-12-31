# nix build .#checks.x86_64-linux.module
{ lib, pkgs, ... }:

let
  # The grant the shell bootstrap writes. The test fails here when that line
  # changes, so that the module cannot drift from it unnoticed.
  bootstrap = builtins.readFile ../scripts/new-agent.sh;
  grantLine = ''printf '%s ALL=(%s) NOPASSWD: ALL\n' "$OPERATOR" "$USER" > "$tmp"'';
  fakeClaude = pkgs.writeShellScriptBin "claude" ''printf 'claude'; printf ' [%s]' "$@"; echo'';
in
assert lib.assertMsg (lib.hasInfix grantLine bootstrap)
  "scripts/new-agent.sh writes a different sudoers line; update nix/module.nix and this test";
{
  name = "subdo-module";

  nodes.machine = {
    imports = [ ./module.nix ];

    programs.subdo = {
      enable = true;
      agents = {
        agent_alice.operator = "deploy";
        agent_bob = { operator = "other"; backend = "ollama"; };
        carla = { operator = "deploy"; backend = "claude"; model = "m1"; };
        agent_none.operator = null;
      };
    };

    users.users = {
      deploy = { isNormalUser = true; };
      other = { isNormalUser = true; };
      stranger = { isNormalUser = true; };
    };
    environment.systemPackages = [ fakeClaude ];
    services.openssh.enable = true;
  };

  testScript = ''
    import re

    start_all()
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("sshd.service")
    agents = ["agent_alice", "agent_bob", "carla", "agent_none"]
    for a in agents:
        machine.wait_for_unit(f"subdo-setup-{a}.service")

    def run(user, command, ok=True):
        full = f"su - {user} -c '{command}' </dev/null 2>&1"
        return machine.succeed(full) if ok else machine.fail(full)

    with subtest("users, homes and the shared directory"):
        for a in agents:
            t.assertEqual(machine.succeed(f"stat -c '%U:%G %a' /home/{a}").strip(), f"{a}:subdo-{a} 700")
            t.assertEqual(set(machine.succeed(f"id -nG {a}").split()), {f"subdo-{a}", "agents"})
            t.assertIn(machine.succeed(f"getent shadow {a} | cut -d: -f2").strip(), ["!", "!*", "*"])
            t.assertTrue(machine.succeed(f"getent passwd {a}").strip().endswith("/bin/nologin"))
            machine.fail(f"su - {a} -c true </dev/null")
        t.assertEqual(machine.succeed("stat -c '%U:%G %a' /var/lib/agents/shared").strip(), "root:agents 2770")

    with subtest("the sudo rules are the bootstrap's, and nothing else"):
        machine.succeed("visudo -c")
        # "#" also starts a rule for a user id (#0, #-1) and #include(dir).
        lines = [re.sub(r"\s+", " ", line).strip() for line in machine.succeed("cat /etc/sudoers").splitlines()]
        lines = [line for line in lines if line and not re.match(r"#(?!-?\d|include)", line)]
        defaults = {line for line in lines if line.startswith("Defaults")}
        rules = set(lines) - defaults
        t.assertEqual(defaults, {f"Defaults:root,%wheel env_keep+={v}" for v in ["TERMINFO_DIRS", "TERMINFO"]})
        expected = {f"{o} ALL=({a}) NOPASSWD: ALL"
                    for o, a in [("deploy", "agent_alice"), ("other", "agent_bob"), ("deploy", "carla")]}
        stock = {"root ALL=(ALL:ALL) SETENV: ALL", "%wheel ALL=(ALL:ALL) SETENV: ALL"}
        t.assertEqual(rules, expected | stock)

    with subtest("an operator reaches their agents and no one else"):
        t.assertEqual(run("deploy", "subdo agent_alice whoami").strip(), "agent_alice")
        t.assertEqual(run("deploy", "subdo carla whoami").strip(), "carla")
        t.assertEqual(run("other", "subdo agent_bob whoami").strip(), "agent_bob")
        for user, target in [
            ("deploy", "agent_bob"), ("deploy", "agent_none"), ("deploy", "root"), ("deploy", "other"),
            ("other", "agent_alice"), ("other", "root"),
            ("stranger", "agent_alice"), ("stranger", "root"),
            ("agent_alice", "root"), ("agent_alice", "carla"), ("agent_alice", "deploy"),
        ]:
            run(user, f"sudo -n -u {target} true", ok=False)
        run("deploy", "sudo -n -u agent_alice -g root true", ok=False)
        run("deploy", "sudo -n -g wheel true", ok=False)

    with subtest("the login environment comes from the template and the options"):
        env = run("deploy", "subdo agent_alice env")
        for line in ["AGENT_NAME=alice", "AGENT_BACKEND=pu.sh", "AGENT_MODEL=gpt-5.5", "AGENT_PROVIDER=openai",
                     "AGENT_ROLE=log-analyst", "AGENT_SHARED_DIR=/var/lib/agents/shared", "HOME=/home/agent_alice"]:
            t.assertIn(line, env.splitlines())
        env = run("other", "subdo agent_bob env")
        for line in ["AGENT_NAME=bob", "AGENT_BACKEND=ollama", "AGENT_MODEL=qwen3:0.6b", "AGENT_PROVIDER=ollama"]:
            t.assertIn(line, env.splitlines())
        t.assertIn("AGENT_NAME=carla", run("deploy", "subdo carla env").splitlines())
        machine.succeed("test -x /home/agent_alice/bin/grep-errors")
        t.assertIn("agent_alice", run("deploy", "subdo --list") + machine.succeed("subdo --list"))
        t.assertIn("[--model] [m1]", run("deploy", "subdo carla agent-ask hello"))

    with subtest("agents share the shared directory, and only that"):
        run("deploy", "subdo agent_alice touch /var/lib/agents/shared/note")
        t.assertEqual(machine.succeed("stat -c %G /var/lib/agents/shared/note").strip(), "agents")
        run("other", "subdo agent_bob ls /var/lib/agents/shared/note")
        run("other", "subdo agent_bob ls /home/agent_alice", ok=False)
        run("stranger", "ls /var/lib/agents/shared", ok=False)

    with subtest("setup keeps the agent's changes and restores the declared keys"):
        machine.succeed(
            "sed -i 's/^export AGENT_MODEL=.*/export AGENT_MODEL=\"changed\"/' /home/agent_alice/.profile",
            "echo 'export MINE=1' >> /home/agent_alice/.profile",
            "echo mine > /home/agent_alice/.plan",
            "rm /home/agent_alice/.project",
            "systemctl restart subdo-setup-agent_alice.service",
        )
        env = run("deploy", "subdo agent_alice env").splitlines()
        t.assertIn("AGENT_MODEL=gpt-5.5", env)
        t.assertIn("MINE=1", env)
        t.assertEqual(machine.succeed("cat /home/agent_alice/.plan").strip(), "mine")
        machine.succeed("test -s /home/agent_alice/.project")
        t.assertEqual(machine.succeed("find /home/agent_alice ! -user agent_alice").strip(), "")

    with subtest("an agent cannot open itself to ssh"):
        machine.succeed("ssh-keygen -q -t ed25519 -N \"\" -f /root/key")
        for u in ["agent_alice", "deploy"]:
            machine.succeed(f"install -d -m 700 -o {u} /home/{u}/.ssh",
                            f"install -m 600 -o {u} /root/key.pub /home/{u}/.ssh/authorized_keys")
        # -n: ssh must not touch the stdin it inherits, which is the test driver's own shell; the driver can hang otherwise.
        ssh = "ssh -n -i /root/key -o BatchMode=yes -o StrictHostKeyChecking=no {}@localhost whoami"
        t.assertEqual(machine.succeed(ssh.format("deploy")).strip(), "deploy")
        machine.fail(ssh.format("agent_alice"))
        # nologin refuses the login too, without DenyUsers.
        machine.succeed("grep -v '^DenyUsers' /etc/ssh/sshd_config > /root/sshd_config",
                        "$(readlink -f $(command -v sshd)) -f /root/sshd_config -o Port=2222 -o PidFile=/root/sshd.pid")
        t.assertEqual(machine.succeed(ssh.replace("ssh -n", "ssh -n -p 2222").format("deploy")).strip(), "deploy")
        t.assertIn("not available", machine.fail(ssh.replace("ssh -n", "ssh -n -p 2222").format("agent_alice") + " 2>&1"))

    with subtest("subdo uses the system's bash, not the caller's"):
        machine.succeed("install -d -m 755 /tmp/evil", "printf '#!/bin/sh\necho evil\n' > /tmp/evil/bash", "chmod 755 /tmp/evil/bash")
        t.assertEqual(run("deploy", "PATH=/tmp/evil:$PATH /run/current-system/sw/bin/bash $(command -v subdo) agent_alice whoami").strip(), "agent_alice")
        t.assertIn("x y", run("deploy", "subdo agent_alice echo \"x y\""))
        t.assertEqual(machine.succeed("subdo agent_alice pwd").strip(), "/home/agent_alice")
  '';
}
