# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/ipmi-metrics.nix
#
# NixOS module that periodically collects the host's own BMC (baseboard
# management controller) sensors and system event log (SEL) fill level and
# writes them as node_exporter textfile metrics. The writer runs in a loop
# with no listening socket and no extra Prometheus scrape job; node_exporter
# reads the resulting file through its textfile collector.
#
# Zero program code lives in this repository: the collection passes are
# performed by either a published package or a script supplied by the
# consumer, both of which accept `loop <textfileDir> <intervalSeconds>` and
# write `ipmi.prom` into that directory. This module only wires the systemd
# service, scheduling and sandboxing around the chosen writer.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.nixbmc.ipmiMetrics;

  # Only referenced when `script` is set (Nix lets are lazy, so defining it
  # here is harmless in package mode). The store-path string of the script is
  # interpolated so both plain paths and derivation outputs keep their store
  # context, without import-from-derivation.
  scriptWrapper = pkgs.writeShellApplication {
    name = "ipmi-metrics";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      cfg.ipmitoolPackage
    ];
    text = ''
      exec ${pkgs.bash}/bin/bash -euo pipefail ${lib.escapeShellArg "${cfg.script}"} "$@"
    '';
  };

  # Defensive: when neither `package` nor `script` is set this is the empty
  # string, so evaluating the assertions below never throws an unhandled
  # null error before the assertion message can be reported.
  execStart =
    if cfg.package != null then
      lib.concatMapStringsSep " " lib.escapeShellArg (
        [ (lib.getExe cfg.package) ]
        ++ cfg.subcommand
        ++ [
          "loop"
          cfg.textfileDir
          (toString cfg.intervalSeconds)
        ]
      )
    else if cfg.script != null then
      lib.concatMapStringsSep " " lib.escapeShellArg [
        (lib.getExe scriptWrapper)
        "loop"
        cfg.textfileDir
        (toString cfg.intervalSeconds)
      ]
    else
      "";
in
{
  options.nixbmc.ipmiMetrics = {
    enable = lib.mkEnableOption "in-band IPMI sensors and event-log textfile metrics writer";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        Published executable package whose main program is invoked as
        `<exe> <subcommand...> loop <textfileDir> <intervalSeconds>`, with
        `ipmitoolPackage` on `PATH`. Mutually exclusive with `script`.
      '';
    };

    subcommand = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "metrics" ];
      description = ''
        Subcommand tokens placed between the package executable and
        `loop <textfileDir> <intervalSeconds>` when `package` is set. Set to
        `[ ]` if the binary accepts `loop` directly. Ignored when `script`
        is set.
      '';
    };

    script = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Path to a bash script accepting `loop <DIR> <INTERVAL>`. The script
        is wrapped with `pkgs.writeShellApplication` with `coreutils`,
        `gawk` and `ipmitoolPackage` on `PATH`. Mutually exclusive with
        `package`.
      '';
    };

    textfileDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/node-exporter-textfile";
      description = ''
        Directory where `ipmi.prom` is written atomically. Must be a
        non-empty absolute path.
      '';
    };

    intervalSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 60;
      description = "Seconds between collection passes.";
    };

    restartSec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Systemd `RestartSec` in seconds.";
    };

    nice = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = "Systemd `Nice` scheduling priority.";
    };

    ipmitoolPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.ipmitool;
      defaultText = lib.literalExpression "pkgs.ipmitool";
      description = ''
        The `ipmitool` package placed on `PATH` for the writer. In script
        mode it is a runtime input of the wrapper; in package mode it is in
        the service `path`.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.package != null) != (cfg.script != null);
        message = "nixbmc.ipmiMetrics: set exactly one of package or script when enabled.";
      }
      {
        assertion = cfg.textfileDir != "" && lib.hasPrefix "/" cfg.textfileDir;
        message = "nixbmc.ipmiMetrics.textfileDir must be a non-empty absolute path.";
      }
    ];

    systemd.services.ipmi-metrics = {
      description = "BMC sensors and event-log fill level as textfile metrics";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-tmpfiles-setup.service" ];
      unitConfig.ConditionPathIsDirectory = cfg.textfileDir;
      path = lib.optionals (cfg.package != null) [ cfg.ipmitoolPackage ];
      serviceConfig = {
        ExecStart = execStart;
        Restart = "always";
        RestartSec = cfg.restartSec;
        Nice = cfg.nice;
        # The writer opens the in-band BMC device (root only) and writes one
        # file in the textfile directory; everything else stays read-only.
        ProtectSystem = "strict";
        ReadWritePaths = [ cfg.textfileDir ];
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
  };
}
