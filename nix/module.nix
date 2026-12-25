# Declares agent users: what scripts/new-agent.sh does with useradd and
# /etc/sudoers.d, as NixOS configuration.
{ config, lib, pkgs, ... }:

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
        assertion = user != "root" && config.users.users.${user}.uid != 0;
        message = "programs.subdo.agents.${user}: root cannot be an agent; its operator would get root.";
      }
      {
        assertion = a.operator != user;
        message = "programs.subdo.agents.${user}: an agent cannot be its own operator.";
      }
    ]) cfg.agents);

    environment.systemPackages = [ cfg.package pkgs.curl pkgs.jq ];

    users.groups = lib.mapAttrs (_: _: { }) cfg.agents // { ${sharedGroup} = { }; };
    users.users = lib.mapAttrs (user: a: {
      isNormalUser = true;
      description = "subdo agent";
      group = user;
      extraGroups = [ sharedGroup ];
      homeMode = "700";
      shell = a.shell;
    }) cfg.agents;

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
