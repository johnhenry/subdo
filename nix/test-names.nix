# Agents whose name already means something on the system.
{ lib, pkgs, ... }:

let
  long = "agent_with_a_name_of_25_c";
  agents = [ "wheel" "shadow" "docker" "builders" "undeclared" long ];
in
{
  name = "subdo-module-names";

  nodes.machine = { config, ... }: {
    imports = [ ./module.nix ];

    programs.subdo = {
      enable = true;
      agents = lib.genAttrs agents (_: { operator = "deploy"; });
    };
    users.users = {
      deploy.isNormalUser = true;
      # Replaced by an agent in the specialisation below.
      former = lib.mkIf (config.specialisation != { }) { isNormalUser = true; };
    };

    users.groups.builders = { };
    virtualisation.docker.enable = true;
    security.sudo.wheelNeedsPassword = false;
    # Rules for groups: one that is declared without a gid, one that is not
    # declared at all.
    security.sudo.extraRules = [
      { groups = [ "builders" "undeclared" ]; commands = [ { command = "ALL"; options = [ "NOPASSWD" ]; } ]; }
    ];
    environment.etc."builders-only" = { text = "secret"; mode = "0640"; group = "builders"; };

    # These take the names of accounts that the test makes by hand, and of `former`.
    specialisation = lib.genAttrs [ "person" "daemon1" "former" ] (name: {
      configuration.programs.subdo.agents.${name}.operator = "deploy";
    });
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    agents = ${builtins.toJSON agents}
    for a in agents:
        machine.wait_for_unit(f"subdo-setup-{a}.service")

    def run(user, command, ok=True):
        full = f"su - {user} -c '{command}' </dev/null 2>&1"
        return machine.succeed(full) if ok else machine.fail(full)

    with subtest("an agent is not in the group it is called after"):
        for a in agents:
            t.assertEqual(run("deploy", f"subdo {a} whoami").strip(), a)
            t.assertEqual(set(machine.succeed(f"id -nG {a}").split()), {f"subdo-{a}", "agents"})
            t.assertNotEqual(machine.succeed(f"id -u {a}").strip(), "0")
            t.assertNotEqual(machine.succeed(f"id -g {a}").strip(), "0")
            t.assertEqual(machine.succeed(f"stat -c '%U:%G %a' /home/{a}").strip(), f"{a}:subdo-{a} 700")
        for g in ["wheel", "shadow", "docker", "builders"]:
            t.assertEqual(machine.succeed(f"getent group {g} | cut -d: -f4").strip(), "")

    with subtest("its operator gets nothing from that group"):
        for a in agents:
            run("deploy", f"subdo {a} sudo -n true", ok=False)
            run("deploy", f"subdo {a} cat /etc/shadow", ok=False)
            run("deploy", f"subdo {a} cat /etc/builders-only", ok=False)
            run("deploy", f"sudo -n -u {a} -g {a} true", ok=False)
        run("deploy", "sudo -n true", ok=False)
        machine.wait_for_unit("docker.socket")
        machine.succeed("docker ps")
        run("deploy", "subdo docker docker ps", ok=False)

    with subtest("the same groups do give these rights to a member"):
        machine.succeed("useradd -m -G wheel,docker,shadow,builders member")
        run("member", "sudo -n true && cat /etc/shadow /etc/builders-only && docker ps")
        machine.succeed("groupadd undeclared", "useradd -m -G undeclared member2")
        run("member2", "sudo -n true")

    with subtest("agent-set keeps the owner of the files"):
        machine.succeed("agent-set wheel --force-self model=other plan=work")
        t.assertEqual(machine.succeed("find /home/wheel ! -user wheel -o ! -group subdo-wheel").strip(), "")

    base = machine.succeed("readlink -f /run/current-system").strip()

    def switch(name, action):
        return f"{base}/specialisation/{name}/bin/switch-to-configuration {action} 2>&1"

    with subtest("an agent does not take over an account that exists already"):
        machine.succeed("useradd -m -G wheel person", "useradd -r daemon1", "echo mine > /home/person/file")
        for name in ["person", "daemon1", "former"]:
            before = machine.succeed(f"getent passwd {name}; id {name}")
            for action in ["check", "test"]:
                t.assertIn(f"already has a user '{name}'", machine.fail(switch(name, action)))
            t.assertEqual(machine.succeed(f"getent passwd {name}; id {name}"), before)
            t.assertEqual(machine.succeed("readlink -f /run/current-system").strip(), base)
            run("deploy", f"sudo -n -u {name} true", ok=False)
        t.assertEqual(run("person", "cat file").strip(), "mine")

    with subtest("once the account is gone, the name can be used"):
        machine.succeed("userdel -r person")
        machine.succeed(switch("person", "test"))
        machine.wait_for_unit("subdo-setup-person.service")
        t.assertEqual(run("deploy", "subdo person whoami").strip(), "person")
        t.assertEqual(set(machine.succeed("id -nG person").split()), {"subdo-person", "agents"})
        # And a second time, now that the agent exists.
        machine.succeed(switch("person", "test"))
  '';
}
