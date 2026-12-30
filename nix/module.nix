# Declares agent users: what scripts/new-agent.sh does with useradd and
# /etc/sudoers.d, as NixOS configuration.
{ config, options, lib, pkgs, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.programs.subdo;

  sharedGroup = "agents";
  sharedDir = "/var/lib/agents/shared";

  # These names end up in sudoers. Lower case only: an upper-case word there is
  # an alias (or ALL), and a leading "%", "#" or "+" is a group, an id or a
  # netgroup, any of which would grant more than one user access to one agent.
  userName = types.strMatching "[a-z_][a-z0-9_-]*";
  # Written between double quotes in ~/.profile, so no quotes, $, ` or \.
  plainValue = types.strMatching "[A-Za-z0-9._:/@+-]*";

  # The same defaults as scripts/new-agent.sh.
  defaultModel = {
    "pu.sh" = "gpt-5.5";
    ollama = "qwen3:0.6b";
    pi = "ollama/qwen3:0.6b";
    apfel = "apple-on-device";
    ds4 = "deepseek-v4-flash";
    claude = "claude-sonnet-4-6";
    codex = "gpt-5.1-codex";
    copilot = "";
    cursor-agent = "";
  };

  # agents/<user>, else agents/<user without agent_>, else agents/alice.
  templates = ../agents;
  bare = user: lib.removePrefix "agent_" user;
  hasTemplate = name: builtins.pathExists (templates + "/${name}");
  templateFor = user:
    if hasTemplate user then templates + "/${user}"
    else if hasTemplate (bare user) then templates + "/${bare user}"
    else templates + "/alice";
  identityFor = user: if !hasTemplate user && hasTemplate (bare user) then bare user else user;

  agent = { name, config, ... }: {
    options = {
      operator = mkOption {
        type = types.nullOr userName;
        example = "deploy";
        description = ''
          The one user who may run commands as this agent without a password
          (`<operator> ALL=(<agent>) NOPASSWD: ALL`). `null` writes no sudo
          rule, like `--no-sudoers`.
        '';
      };
      backend = mkOption {
        type = types.enum (lib.attrNames defaultModel);
        default = "pu.sh";
        description = "AGENT_BACKEND. The backend's own command is not installed by this module.";
      };
      model = mkOption {
        type = plainValue;
        default = defaultModel.${config.backend};
        defaultText = lib.literalMD "the backend's default, as in `scripts/new-agent.sh`";
        description = "AGENT_MODEL.";
      };
      template = mkOption {
        type = types.path;
        default = templateFor name;
        defaultText = lib.literalMD "`agents/<name>` in this repository (also without an `agent_` prefix), else `agents/alice`";
        description = ''
          Directory whose files are copied into the agent's home. Only files
          that are missing there are copied. It ends up in the world-readable
          Nix store: put no keys in it.
        '';
      };
      shell = mkOption {
        type = types.either types.shellPackage types.path;
        default = pkgs.bashInteractive;
        defaultText = lib.literalExpression "pkgs.bashInteractive";
        description = ''
          Login shell. `sudo -i`, which subdo uses, runs the command through
          it, so `nologin` makes the agent unusable. The account has no
          password and sshd is told to refuse it.
        '';
      };
    };
  };

  setup = user: a: pkgs.writeShellScript "subdo-setup-${user}" ''
    set -euo pipefail
    umask 022
    template=${lib.escapeShellArg "${a.template}"}

    # Fill the gaps from the template; never overwrite.
    cd "$template"
    find . -mindepth 1 -type d -print0 | while IFS= read -r -d "" d; do
      mkdir -p "$HOME/$d"
    done
    find . \( -type f -o -type l \) -print0 | while IFS= read -r -d "" f; do
      [ -e "$HOME/$f" ] || [ -L "$HOME/$f" ] && continue
      mode=0644; [ -x "$f" ] && mode=0755
      install -m "$mode" "$f" "$HOME/$f"
    done
    cd "$HOME"

    # The declared keys win over what is in ~/.profile; other lines stay.
    touch .profile
    set_env() {
      if grep -qE "^export $1=" .profile; then
        sed -i -E "s|^export $1=.*|export $1=\"$2\"|" .profile
      else
        printf 'export %s="%s"\n' "$1" "$2" >> .profile
      fi
    }
    set_env AGENT_NAME "${identityFor user}"
    set_env AGENT_BACKEND "${a.backend}"
    set_env AGENT_MODEL "${a.model}"
    set_env AGENT_SHARED_DIR "${sharedDir}"
    ${lib.optionalString (a.backend == "pu.sh") "set_env AGENT_PROVIDER openai"}
    ${lib.optionalString (lib.elem a.backend [ "ollama" "pi" ]) "set_env AGENT_PROVIDER ollama"}
  '';

  # The agent's own group. Not just the agent's name: an agent called "wheel" or
  # "docker" would then be in that group, with its sudo rules and files. Those
  # can name a group that is declared nowhere, so looking for a clash is not
  # enough.
  groupOf = user:
    if lib.stringLength user <= 25 then "subdo-${user}"
    else throw "programs.subdo.agents.${user}: the name is longer than 25 characters (its group is subdo-<name>, and NixOS allows 31).";

  # Where users.users.<name> or users.groups.<name> is defined. This module
  # defines each agent's once, so more than one means that the name is taken.
  # The merged value does not show that, and neither does a missing uid or gid.
  definitions = option: name:
    map (d: d.file) (lib.filter
      (d: d.value ? ${name} && isDefined d.value.${name})
      option.definitionsWithLocations);
  # Not under a false mkIf.
  isDefined = v:
    let type = v._type or null; in
    if type == "if" then v.condition && isDefined v.content
    else if type == "merge" then lib.any isDefined v.contents
    else if type == "override" || type == "order" then isDefined v.content
    else true;
  takenBy = option: name: lib.concatStringsSep ", "
    (lib.unique (lib.remove (toString ./module.nix) (definitions option name)));
  definedOnce = option: name: lib.length (definitions option name) == 1;
  # Accounts have a `name` that can differ from the attribute's.
  otherWithName = set: name: lib.attrNames (lib.filterAttrs (key: v: key != name && v.name == name) set);

  # A group can list its members itself; NixOS adds those from extraGroups.
  memberOf = user: lib.attrNames (lib.filterAttrs
    (_: g: g.name != sharedGroup && lib.elem user g.members)
    config.users.groups);

  # Settings that give the agent more than an account of its own. They can be
  # meant, so they are a warning. extraConfig is text and is not looked at.
  sudoRulesFor = user: lib.filter
    (r: r.commands != [ ] && (lib.elem user r.users || lib.elem "ALL" r.users || lib.elem sharedGroup r.groups || lib.elem (groupOf user) r.groups))
    config.security.sudo.extraRules;
  nixTrusts = user: lib.any
    (t: lib.elem t [ "*" user "@${sharedGroup}" "@${groupOf user}" ])
    (config.nix.settings.trusted-users or [ ]);

  # systemd runs a DynamicUser service as an existing user of that name.
  isTrue = v: lib.elem v [ true 1 "1" "yes" "true" "on" "y" "t" ];
  dynamicUnits = user: lib.attrNames (lib.filterAttrs
    (unit: s: isTrue (s.serviceConfig.DynamicUser or false) && (s.serviceConfig.User or (lib.head (lib.splitString "@" unit))) == user)
    config.systemd.services);

  declaredUsers = map (u: u.name) (lib.filter (u: u.enable) (lib.attrValues config.users.users));

  granted = lib.filterAttrs (_: a: a.operator != null) cfg.agents;
in
{
  options.programs.subdo = {
    enable = lib.mkEnableOption "subdo and the agent users declared in {option}`programs.subdo.agents`";

    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = lib.literalMD "built from this repository";
      description = "The subdo package.";
    };

    agents = mkOption {
      type = types.attrsOf (types.submodule agent);
      default = { };
      example = lib.literalExpression ''
        {
          agent_alice.operator = "deploy";
          agent_bob = { operator = "deploy"; backend = "ollama"; };
        }
      '';
      description = "Agent users, by user name.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = granted == { } || config.security.sudo.enable;
        message = "programs.subdo.agents with an operator need security.sudo.enable; the rules are not written for sudo-rs.";
      }
    ] ++ lib.concatLists (lib.mapAttrsToList (user: a: [
      {
        assertion = userName.check user;
        message = "programs.subdo.agents: '${user}' is not a plain lower-case user name.";
      }
      {
        assertion = user != "root" && (config.users.users.${user}.uid or null) != 0;
        message = "programs.subdo.agents.${user}: root cannot be an agent; its operator would get root.";
      }
      {
        assertion = definedOnce options.users.users user && otherWithName config.users.users user == [ ];
        message = "programs.subdo.agents.${user}: the user '${user}' is also declared in ${
          let files = takenBy options.users.users user; in if files == "" then "users.users" else files
        }. An agent needs an account of its own: its operator can do everything as that user. Choose another name.";
      }
      {
        assertion = definedOnce options.users.groups (groupOf user) && otherWithName config.users.groups (groupOf user) == [ ];
        message = "programs.subdo.agents.${user}: the group '${groupOf user}' is also declared elsewhere; it has to be the agent's own.";
      }
      {
        # Some ways to change every account, such as an extended submodule, leave
        # no second definition; look at the result as well.
        assertion =
          let u = config.users.users.${user} or null; g = config.users.groups.${groupOf user} or null;
          in u != null && u.name == user && u.group == groupOf user
            && g != null && g.name == groupOf user && g.gid != 0;
        message = "programs.subdo.agents.${user}: something else in the configuration changes the agent's user or group.";
      }
      {
        assertion = memberOf user == [ ];
        message = "programs.subdo.agents.${user}: users.groups.<name>.members puts the agent in ${lib.concatStringsSep ", " (memberOf user)}. An agent is only in its own group and '${sharedGroup}'.";
      }
      {
        assertion = dynamicUnits user == [ ];
        message = "programs.subdo.agents.${user}: ${lib.concatStringsSep ", " (dynamicUnits user)} (DynamicUser) would run as this agent. Choose another name.";
      }
      {
        assertion = a.operator != null -> !(cfg.agents ? ${a.operator});
        message = "programs.subdo.agents.${user}: the operator '${toString a.operator}' is an agent; whoever operates that one would reach this one too.";
      }
      {
        assertion = a.operator != null -> lib.elem a.operator declaredUsers;
        message = "programs.subdo.agents.${user}: the operator '${toString a.operator}' is not declared in users.users.";
      }
    ]) cfg.agents);

    warnings = lib.concatLists (lib.mapAttrsToList (user: _:
      lib.optional (sudoRulesFor user != [ ])
        "programs.subdo.agents.${user}: security.sudo.extraRules has a rule that lets the agent itself use sudo."
      ++ lib.optional (nixTrusts user)
        "programs.subdo.agents.${user}: nix.settings.trusted-users includes the agent; a trusted user can become root."
    ) cfg.agents);

    environment.systemPackages = [ cfg.package pkgs.curl pkgs.jq ];

    users.groups = lib.mapAttrs' (user: _: lib.nameValuePair (groupOf user) { }) cfg.agents // { ${sharedGroup} = { }; };
    users.users = lib.mapAttrs (user: a: {
      isNormalUser = true;
      description = "subdo agent";
      # Forced, so that a taken name gets the message above, not a conflict.
      group = lib.mkForce (groupOf user);
      extraGroups = [ sharedGroup ];
      homeMode = "700";
      shell = a.shell;
    }) cfg.agents;

    # The configuration does not show accounts made with useradd, or from LDAP.
    # NixOS would take such an account over, with its id, password, groups and
    # home, and so would an agent that replaces a declared user. Only accounts
    # of this module have the agent's group as their primary one.
    system.preSwitchChecks = lib.mkIf (cfg.agents != { }) {
      subdo-agents = ''
        status=0
        ${lib.concatStrings (lib.mapAttrsToList (user: _: ''
          if ${lib.getExe pkgs.getent} passwd ${user} >/dev/null &&
             [ "$(${pkgs.coreutils}/bin/id -gn ${user} 2>/dev/null)" != ${groupOf user} ]; then
            echo "programs.subdo.agents.${user}: this system already has a user '${user}' that is not an agent."
            echo "Choose another name, or first remove that user and its files, which the agent would own."
            status=1
          fi
        '') cfg.agents)}
        exit "$status"
      '';
    };

    # `<operator> ALL=(<agent>) NOPASSWD: ALL`, the line new-agent.sh writes.
    # runAs has to be set: NixOS's default is every user and group.
    security.sudo.extraRules = lib.mapAttrsToList (user: a: {
      users = [ a.operator ];
      runAs = user;
      commands = [ { command = "ALL"; options = [ "NOPASSWD" ]; } ];
    }) granted;

    # An agent owns its home, so it could give itself an authorized_keys file.
    services.openssh.settings.DenyUsers = lib.mkIf (cfg.agents != { }) (lib.attrNames cfg.agents);

    systemd.tmpfiles.settings.subdo.${sharedDir}.d = {
      mode = "2770";
      user = "root";
      group = sharedGroup;
    };

    # As the agent, not as root: the agent controls what is in its home.
    systemd.services = lib.mapAttrs' (user: a: lib.nameValuePair "subdo-setup-${user}" {
      description = "Home directory of the subdo agent ${user}";
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.findutils pkgs.gnugrep pkgs.gnused ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = user;
        ExecStart = setup user a;
      };
    }) cfg.agents;
  };
}
