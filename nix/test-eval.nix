# Which configurations the module refuses. Evaluation only, no machine.
{ nixpkgs, pkgs }:

let
  inherit (pkgs) lib;

  failures = module:
    let
      system = nixpkgs.lib.nixosSystem {
        modules = [
          ./module.nix
          {
            nixpkgs.pkgs = pkgs;
            system.stateVersion = lib.trivial.release;
            programs.subdo.enable = true;
            users.users.deploy.isNormalUser = true;
          }
          module
        ];
      };
    in
    map (a: a.message) (lib.filter (a: !a.assertion && lib.hasInfix "programs.subdo" a.message) system.config.assertions);

  agent = name: { programs.subdo.agents.${name}.operator = "deploy"; };
  with' = name: module: { imports = [ (agent name) module ]; };

  # The names of groups that exist are fine: the agent is not in the group.
  accepted = {
    ordinary = agent "agent_alice";
    wheel = agent "wheel";
    shadow = agent "shadow";
    docker = with' "docker" { virtualisation.docker.enable = true; };
    group-without-gid = with' "builders" { users.groups.builders = { }; };
    operator-root = { programs.subdo.agents.agent_alice.operator = "root"; };
    no-operator = { programs.subdo.agents.agent_alice.operator = null; };
    user-under-false-condition = with' "agent_alice" { users.users.agent_alice = lib.mkIf false { isNormalUser = true; }; };
    two-files-one-agent = with' "agent_alice" { programs.subdo.agents.agent_alice.backend = "ollama"; };
    service-as-agent = with' "agent_alice" {
      systemd.services.job = { script = "true"; serviceConfig.User = "agent_alice"; };
    };
  };

  # name = [ configuration, a part of the expected message ]
  refused = {
    root = [ (agent "root") "root cannot be an agent" ];
    normal-user = [ (with' "bob" { users.users.bob.isNormalUser = true; }) "'bob' is also declared" ];
    system-user = [
      (with' "daemon1" { users.users.daemon1 = { isSystemUser = true; group = "daemon1"; }; users.groups.daemon1 = { }; })
      "'daemon1' is also declared"
    ];
    nixos-user = [ (agent "nobody") "'nobody' is also declared" ];
    nixos-service-user = [ (with' "sshd" { services.openssh.enable = true; }) "'sshd' is also declared" ];
    nix-build-user = [ (agent "nixbld1") "'nixbld1' is also declared" ];
    weakly-declared = [ (with' "bob" { users.users.bob = lib.mkDefault { isNormalUser = true; }; }) "'bob' is also declared" ];
    old-option-name = [ (with' "bob" { users.extraUsers.bob.isNormalUser = true; }) "'bob' is also declared" ];
    in-wheel-elsewhere = [ (with' "bob" { users.users.bob.extraGroups = [ "wheel" ]; }) "'bob' is also declared" ];
    other-attribute-same-name = [
      (with' "bob" { users.users.robert = { name = "bob"; isNormalUser = true; }; })
      "'bob' is also declared"
    ];
    group-by-submodule = [
      (with' "bob" ({ lib, ... }: {
        options.users.users = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule { config.group = lib.mkOverride 40 "wheel"; });
        };
      }))
      "changes the agent's user or group"
    ];
    own-group-elsewhere = [ (with' "bob" { users.groups.subdo-bob.gid = 0; }) "the group 'subdo-bob' is also declared" ];
    own-group-other-attribute = [ (with' "bob" { users.groups.x.name = "subdo-bob"; }) "the group 'subdo-bob' is also declared" ];
    dynamic-user = [
      (with' "svc" { systemd.services.svc = { script = "true"; serviceConfig.DynamicUser = true; }; })
      "would run as this agent"
    ];
    dynamic-user-named = [
      (with' "svc" { systemd.services.other = { script = "true"; serviceConfig = { DynamicUser = "yes"; User = "svc"; }; }; })
      "would run as this agent"
    ];
    dynamic-user-template = [
      (with' "svc" { systemd.services."svc@" = { script = "true"; serviceConfig.DynamicUser = true; }; })
      "would run as this agent"
    ];
    own-operator = [ { programs.subdo.agents.bob.operator = "bob"; } "is an agent" ];
    operator-chain = [ (with' "bob" { programs.subdo.agents.carla.operator = "bob"; }) "the operator 'bob' is an agent" ];
    operator-missing = [ { programs.subdo.agents.bob.operator = "nobody-here"; } "is not declared" ];
    operator-disabled = [ (with' "bob" { users.users.deploy.enable = false; }) "is not declared" ];
    sudo-rs = [ (with' "bob" { security.sudo.enable = false; security.sudo-rs.enable = true; }) "need security.sudo.enable" ];
  };

  wrong =
    lib.concatLists (lib.mapAttrsToList
      (name: module: let f = failures module; in lib.optional (f != [ ]) "${name}: refused: ${toString f}")
      accepted)
    ++ lib.concatLists (lib.mapAttrsToList
      (name: c:
        let f = failures (lib.head c); in
        lib.optional (!lib.any (lib.hasInfix (lib.last c)) f) "${name}: not refused as expected: ${toString f}")
      refused);
in
assert lib.assertMsg (wrong == [ ]) (lib.concatStringsSep "\n" wrong);
pkgs.runCommand "subdo-module-eval" { } ''
  echo "${toString (lib.length (lib.attrNames accepted))} accepted, ${toString (lib.length (lib.attrNames refused))} refused" | tee $out
''
