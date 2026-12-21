# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/default.nix
#
# Proves the nixbmc option surface behaves, both directions and both backends: enabling
# `nixbmc.ipmitool`/`.flashrom` produces exactly the expected package + kernel-module entries (or
# archPackages entries, on the Arch/system-manager side), and a disabled module (the default, and
# every "enable=true but every tool left off" shape) produces NOTHING -- not defaults, nothing at
# all. `ipmitool.inBand` gets the same both-directions treatment: true (the default) loads the
# kernel modules on NixOS, false installs the binary and touches nothing kernel-shaped, and on
# the Arch backend true raises an eval-time assertion rather than silently doing nothing.
#
# WHY A HAND-STUBBED `lib.evalModules` AND NOT NixOS's OWN eval-config.nix: a real NixOS
# system composes hundreds of default modules, which means `environment.systemPackages` and
# `boot.kernelModules` are never actually empty on a real system -- the base profile alone
# populates dozens of packages and a handful of autodetected kernel modules (confirmed by
# hand: eval-config.nix's own default system put ~80 packages and ["atkbd" "loop"] into those
# two lists before this module ever touched them). Testing "disabled produces []" against
# that would be testing NixOS's base profile, not this module. A minimal stub declaring only
# the surface this module actually writes makes "nothing" a checkable, exact value instead of
# an unknowable moving target, at the cost of not exercising the option TYPES themselves
# (already ordinary/well-tested NixOS primitives, not this module's own risk surface).
#
# TWO STUBS, DELIBERATELY DIFFERENT SHAPES. The NixOS stub carries `environment.systemPackages`
# and `boot.kernelModules`, the two surfaces modules/nixos.nix writes into. The Arch stub carries
# neither `environment.systemPackages` (modules/arch.nix never writes it -- see that file's own
# header for why) NOR `boot.kernelModules`: that option genuinely does not exist on the
# system-manager plane, so a check exercising this backend must fail LOUDLY -- an eval-time "the
# option does not exist" error, not a silently-ignored write -- if modules/arch.nix ever regresses
# into trying to set it. `assertions` is stubbed on the Arch side because a real system-manager
# tree provides it itself, the same convention nixarch's and nixremote's own checks/default.nix
# already stub it under.
{
  pkgs,
  lib,
  nixosModule,
  ipmiMetricsModule,
  archModule,
}:
let
  nixosStub = {
    options.environment.systemPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
    };
    options.boot.kernelModules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    options.systemd.services = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      default = { };
    };
    options.assertions = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
    };
  };

  evalNixos =
    settings:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        nixosStub
        nixosModule
        { nixbmc = settings; }
      ];
    }).config;

  archStub = {
    options.assertions = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
    };
  };

  evalArch =
    settings:
    (lib.evalModules {
      modules = [
        archStub
        archModule
        { nixbmc = settings; }
      ];
    }).config;

  failedAssertionMessages = c: map (a: a.message) (lib.filter (a: !a.assertion) c.assertions);

  check = name: ok: detail: { inherit name ok detail; };

  results = [
    # ── DISABLED MEANS NOTHING, not "loaded with defaults" (NixOS backend) ──────────────────
    (check "nixos: the module is disabled by default: no packages, no kernel modules"
      (
        let
          c = evalNixos { };
        in
        c.environment.systemPackages == [ ]
        && c.boot.kernelModules == [ ]
        && c.systemd.services == { }
        && failedAssertionMessages c == [ ]
      )
      "expected environment.systemPackages == [], boot.kernelModules == [], systemd.services == {} and no failed assertions with nixbmc left entirely unconfigured"
    )

    (check
      "nixos: nixbmc.enable = true with both tools left at their false default installs and loads nothing"
      (
        let
          c = evalNixos { enable = true; };
        in
        c.environment.systemPackages == [ ] && c.boot.kernelModules == [ ]
      )
      "ipmitool.enable and flashrom.enable both default to false -- the top-level enable alone must be a no-op"
    )

    (check "nixos: a sub-tool enabled without the top-level nixbmc.enable does nothing"
      (
        let
          c = evalNixos { ipmitool.enable = true; };
        in
        c.environment.systemPackages == [ ] && c.boot.kernelModules == [ ]
      )
      "config is behind lib.mkIf cfg.enable -- the top-level gate must be respected even when a sub-tool is individually turned on"
    )

    # ── ipmitool, in-band (default): package + BOTH kernel modules, nothing flashrom-shaped ──
    (check
      "nixos: ipmitool.enable (inBand default true) installs ipmitool and loads exactly ipmi_devintf + ipmi_si"
      (
        let
          c = evalNixos {
            enable = true;
            ipmitool.enable = true;
          };
        in
        c.environment.systemPackages == [ pkgs.ipmitool ]
        &&
          c.boot.kernelModules == [
            "ipmi_devintf"
            "ipmi_si"
          ]
      )
      "expected systemPackages == [ipmitool] and kernelModules == [ipmi_devintf ipmi_si] with only ipmitool.enable set (inBand left at its default)"
    )

    (check
      "nixos: ipmitool.enable with inBand explicitly true still loads exactly ipmi_devintf + ipmi_si (regression guard on the default)"
      (
        let
          c = evalNixos {
            enable = true;
            ipmitool = {
              enable = true;
              inBand = true;
            };
          };
        in
        c.environment.systemPackages == [ pkgs.ipmitool ]
        &&
          c.boot.kernelModules == [
            "ipmi_devintf"
            "ipmi_si"
          ]
      )
      "an explicit inBand = true must behave identically to the implicit default -- same packages, same kernel modules"
    )

    # ── ipmitool, out-of-band client (inBand = false): binary only, ZERO kernel modules ─────
    (check "nixos: ipmitool.enable with inBand = false installs ipmitool and loads zero kernel modules"
      (
        let
          c = evalNixos {
            enable = true;
            ipmitool = {
              enable = true;
              inBand = false;
            };
          };
        in
        c.environment.systemPackages == [ pkgs.ipmitool ] && c.boot.kernelModules == [ ]
      )
      "an out-of-band-only client has no /dev/ipmi0 of its own -- inBand = false must install the binary and load NO kernel module at all"
    )

    # ── flashrom: package only, no kernel modules, unaffected by inBand ─────────────────────
    (check "nixos: flashrom.enable installs flashrom and loads no kernel modules at all"
      (
        let
          c = evalNixos {
            enable = true;
            flashrom.enable = true;
          };
        in
        c.environment.systemPackages == [ pkgs.flashrom ] && c.boot.kernelModules == [ ]
      )
      "flashrom needs no in-band IPMI kernel interface -- boot.kernelModules must stay empty with only flashrom.enable set"
    )

    # ── both together: both packages, still only the IPMI modules (flashrom contributes none) ─
    (check "nixos: both tools enabled together install both packages and only the IPMI kernel modules"
      (
        let
          c = evalNixos {
            enable = true;
            ipmitool.enable = true;
            flashrom.enable = true;
          };
        in
        c.environment.systemPackages == [
          pkgs.ipmitool
          pkgs.flashrom
        ]
        &&
          c.boot.kernelModules == [
            "ipmi_devintf"
            "ipmi_si"
          ]
      )
      "expected both packages present, in ipmitool-then-flashrom option-declaration order, and kernelModules unaffected by flashrom.enable"
    )

    # ── archPackages: the platform-neutral output both backends can read ────────────────────
    (check "archPackages is empty when the module is disabled" (
      (evalNixos { }).nixbmc.archPackages == [ ]
    ) "expected nixbmc.archPackages == [] with nixbmc left entirely unconfigured")

    (check "archPackages contains ipmitool when ipmitool.enable is set" (
      (evalNixos {
        enable = true;
        ipmitool.enable = true;
      }).nixbmc.archPackages == [ "ipmitool" ]
    ) "expected nixbmc.archPackages == [\"ipmitool\"] with only ipmitool.enable set")

    (check "archPackages contains flashrom when flashrom.enable is set, and both when both are"
      (
        (evalNixos {
          enable = true;
          flashrom.enable = true;
        }).nixbmc.archPackages == [ "flashrom" ]
        &&
          (evalNixos {
            enable = true;
            ipmitool.enable = true;
            flashrom.enable = true;
          }).nixbmc.archPackages == [
            "ipmitool"
            "flashrom"
          ]
      )
      "expected [\"flashrom\"] with only flashrom.enable set, and [\"ipmitool\" \"flashrom\"] with both -- inBand plays no part in archPackages either way"
    )

    (check "aurPackages is always empty -- ipmitool and flashrom are both official-repo, never AUR-only"
      (
        (evalNixos { }).nixbmc.aurPackages == [ ]
        &&
          (evalNixos {
            enable = true;
            ipmitool.enable = true;
            flashrom.enable = true;
          }).nixbmc.aurPackages == [ ]
      )
      "nixbmc.aurPackages must stay [] regardless of what's enabled -- it exists only for shape-consistency with nixdev/nixoffice"
    )

    # ── Arch/system-manager backend: no boot.kernelModules to reach, an assertion instead ───
    (check "arch: the module is disabled by default -- no failed assertions, no archPackages"
      (
        let
          c = evalArch { };
        in
        failedAssertionMessages c == [ ] && c.nixbmc.archPackages == [ ]
      )
      "expected zero failed assertions and nixbmc.archPackages == [] with nixbmc left entirely unconfigured"
    )

    (check
      "arch: ipmitool.enable with inBand left at its true default raises exactly one failed assertion"
      (
        let
          c = evalArch {
            enable = true;
            ipmitool.enable = true;
          };
        in
        lib.length (failedAssertionMessages c) == 1
      )
      "inBand = true (the default) cannot be honoured on a plane with no boot.kernelModules -- this must be a loud eval-time assertion failure, not a silent no-op"
    )

    (check
      "arch: ipmitool.enable with inBand = false raises no assertion and publishes archPackages == [ipmitool]"
      (
        let
          c = evalArch {
            enable = true;
            ipmitool = {
              enable = true;
              inBand = false;
            };
          };
        in
        failedAssertionMessages c == [ ] && c.nixbmc.archPackages == [ "ipmitool" ]
      )
      "an out-of-band-only client is a valid shape on this backend -- expected zero failed assertions and archPackages == [\"ipmitool\"]"
    )

    (check
      "arch: flashrom.enable alone raises no assertion (the inBand assertion is gated on ipmitool.enable too) and publishes archPackages == [flashrom]"
      (
        let
          c = evalArch {
            enable = true;
            flashrom.enable = true;
          };
        in
        failedAssertionMessages c == [ ] && c.nixbmc.archPackages == [ "flashrom" ]
      )
      "flashrom never loads a kernel module on any backend, so it must never trip the ipmitool-only inBand assertion, and it must still publish archPackages"
    )

    (check
      "arch: nixbmc.enable = false with ipmitool.enable = true (top-level gate off) raises no assertion"
      (
        let
          c = evalArch { ipmitool.enable = true; };
        in
        failedAssertionMessages c == [ ]
      )
      "the assertion is gated on cfg.enable exactly like every other effect in this module -- the top-level gate must suppress it too, not just the package/kernel-module writes"
    )
  ];

  failed = builtins.filter (r: !r.ok) results;
  report = lib.concatMapStringsSep "\n" (r: "  - ${r.name}: ${r.detail}") failed;

  # ── ipmi-metrics-tests: nixbmc.ipmiMetrics, standalone and via the default ──────
  # Composed against the same hand-written NixOS stub as above (which now also
  # declares systemd.services and assertions). The Arch backend is exercised
  # through evalArch to prove it never gains a systemd.services write.

  evalStandalone =
    settings:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        nixosStub
        ipmiMetricsModule
        { nixbmc.ipmiMetrics = settings; }
      ];
    }).config;

  evalViaDefault =
    settings:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        nixosStub
        nixosModule
        { nixbmc = settings; }
      ];
    }).config;

  stubScript = pkgs.writeText "stub-ipmi-metrics.sh" "exit 0\n";
  stubPkg = pkgs.writeShellScriptBin "stub-cbmc" "exit 0";

  ipmiResults = [
    # 1. Standalone disabled by default: no service, no failed assertions.
    (check "ipmi-metrics: standalone module is disabled by default: no unit, no failed assertions"
      (
        let
          c = evalStandalone { };
        in
        c.systemd.services == { } && failedAssertionMessages c == [ ]
      )
      "expected systemd.services == {} and zero failed assertions with nixbmc.ipmiMetrics left unconfigured"
    )

    # 2. Enabled with neither package nor script: exactly one failed assertion.
    (check "ipmi-metrics: enabled with neither package nor script fails exactly one assertion" (
      let
        c = evalStandalone { enable = true; };
      in
      lib.length (failedAssertionMessages c) == 1
    ) "expected exactly one failed assertion when enabled with neither package nor script set")

    # 3. Enabled with both package and script: exactly one failed assertion.
    (check "ipmi-metrics: enabled with both package and script fails exactly one assertion" (
      let
        c = evalStandalone {
          enable = true;
          package = stubPkg;
          script = stubScript;
        };
      in
      lib.length (failedAssertionMessages c) == 1
    ) "expected exactly one failed assertion when both package and script are set")

    # 4. Enabled with a relative textfileDir (and a valid script): exactly one.
    (check "ipmi-metrics: a relative textfileDir fails exactly one assertion" (
      let
        c = evalStandalone {
          enable = true;
          script = stubScript;
          textfileDir = "relative/path";
        };
      in
      lib.length (failedAssertionMessages c) == 1
    ) "expected exactly one failed assertion for textfileDir = \"relative/path\"")

    # 5. Script mode: exact unit shape and ExecStart tail.
    (check "ipmi-metrics: script mode writes the exact unit with the loop ExecStart"
      (
        let
          c = evalStandalone {
            enable = true;
            script = stubScript;
          };
          u = c.systemd.services.ipmi-metrics;
        in
        failedAssertionMessages c == [ ]
        && c.systemd.services ? ipmi-metrics
        && u.description == "BMC sensors and event-log fill level as textfile metrics"
        && u.wantedBy == [ "multi-user.target" ]
        && u.after == [ "systemd-tmpfiles-setup.service" ]
        && u.unitConfig.ConditionPathIsDirectory == "/var/lib/node-exporter-textfile"
        && u.path == [ ]
        && u.serviceConfig.Restart == "always"
        && u.serviceConfig.RestartSec == 30
        && u.serviceConfig.Nice == 10
        && u.serviceConfig.ProtectSystem == "strict"
        && u.serviceConfig.ReadWritePaths == [ "/var/lib/node-exporter-textfile" ]
        && u.serviceConfig.ProtectHome == true
        && u.serviceConfig.PrivateTmp == true
        && u.serviceConfig.NoNewPrivileges == true
        && lib.hasSuffix " loop /var/lib/node-exporter-textfile 60" u.serviceConfig.ExecStart
      )
      "expected zero failed assertions and the exact ipmi-metrics unit (description, wantedBy, after, ConditionPathIsDirectory, empty path, always/30/10/strict sandbox) with ExecStart ending in loop /var/lib/node-exporter-textfile 60 in script mode"
    )

    # 6. Package mode, default subcommand: ipmitool on path, exact ExecStart.
    (check "ipmi-metrics: package mode puts ipmitool on path and builds the metrics loop ExecStart"
      (
        let
          c = evalStandalone {
            enable = true;
            package = stubPkg;
          };
          u = c.systemd.services.ipmi-metrics;
        in
        failedAssertionMessages c == [ ]
        && u.path == [ pkgs.ipmitool ]
        &&
          u.serviceConfig.ExecStart == lib.concatMapStringsSep " " lib.escapeShellArg [
            (lib.getExe stubPkg)
            "metrics"
            "loop"
            "/var/lib/node-exporter-textfile"
            "60"
          ]
      )
      "expected zero failed assertions, path == [ipmitool], and ExecStart == <exe> 'metrics' 'loop' '/var/lib/node-exporter-textfile' '60' with the default subcommand"
    )

    # 7. Package mode, custom values: no empty subcommand token.
    (check "ipmi-metrics: package mode honours custom subcommand, dir, interval, restartSec and nice"
      (
        let
          c = evalStandalone {
            enable = true;
            package = stubPkg;
            subcommand = [ ];
            textfileDir = "/run/metrics";
            intervalSeconds = 15;
            restartSec = 5;
            nice = 5;
          };
          u = c.systemd.services.ipmi-metrics;
        in
        failedAssertionMessages c == [ ]
        && !lib.hasInfix "''" u.serviceConfig.ExecStart
        &&
          u.serviceConfig.ExecStart == lib.concatMapStringsSep " " lib.escapeShellArg [
            (lib.getExe stubPkg)
            "loop"
            "/run/metrics"
            "15"
          ]
        && u.unitConfig.ConditionPathIsDirectory == "/run/metrics"
        && u.serviceConfig.ReadWritePaths == [ "/run/metrics" ]
        && u.serviceConfig.RestartSec == 5
        && u.serviceConfig.Nice == 5
      )
      "expected ExecStart == <exe> 'loop' '/run/metrics' '15' (no empty subcommand token), ConditionPathIsDirectory and ReadWritePaths == /run/metrics, RestartSec == 5 and Nice == 5"
    )

    # 8a. Via nixosModules.default with the top-level gate off: still works,
    # proving ipmiMetrics.enable is independent of nixbmc.enable.
    (check "ipmi-metrics: via nixosModules.default it works with nixbmc.enable = false"
      (
        let
          c = evalViaDefault {
            enable = false;
            ipmiMetrics = {
              enable = true;
              script = stubScript;
            };
          };
          u = c.systemd.services.ipmi-metrics;
        in
        failedAssertionMessages c == [ ]
        && c.systemd.services ? ipmi-metrics
        && lib.hasSuffix " loop /var/lib/node-exporter-textfile 60" u.serviceConfig.ExecStart
      )
      "expected the ipmi-metrics unit to appear via nixosModules.default even with nixbmc.enable = false -- the two gates are independent"
    )

    # 8b. Via nixosModules.default with the top-level gate on: identical unit.
    (check "ipmi-metrics: via nixosModules.default it works identically with nixbmc.enable = true" (
      let
        c = evalViaDefault {
          enable = true;
          ipmiMetrics = {
            enable = true;
            package = stubPkg;
          };
        };
        u = c.systemd.services.ipmi-metrics;
        expected = lib.concatMapStringsSep " " lib.escapeShellArg [
          (lib.getExe stubPkg)
          "metrics"
          "loop"
          "/var/lib/node-exporter-textfile"
          "60"
        ];
      in
      failedAssertionMessages c == [ ]
      && u.path == [ pkgs.ipmitool ]
      && u.serviceConfig.ExecStart == expected
    ) "expected the identical package-mode unit via nixosModules.default with nixbmc.enable = true")

    # 9. Arch backend unaffected: it declares no systemd.services option and
    # its own assertion behaviour is unchanged.
    (check "ipmi-metrics: the Arch backend is unaffected and gains no systemd.services write"
      (
        let
          c = evalArch { };
        in
        failedAssertionMessages c == [ ]
        && c.nixbmc.archPackages == [ ]
        # The Arch stub deliberately declares no systemd.services option, so a
        # write there would already fail evaluation above; this guards the
        # config shape against a future stub change silently accepting one.
        && !(c ? systemd && c.systemd ? services)
      )
      "expected the Arch backend to stay free of any systemd.services write, with zero failed assertions and empty archPackages when unconfigured"
    )
  ];

  ipmiFailed = builtins.filter (r: !r.ok) ipmiResults;
  ipmiReport = lib.concatMapStringsSep "\n" (r: "  - ${r.name}: ${r.detail}") ipmiFailed;
in
{
  # Named, like nixwatch's own checks/default.nix -- `checks.<system>` is an attrset of
  # derivations, not one derivation, so this stays `{ eval-tests = ...; }` even though there
  # is only one check here today.
  eval-tests =
    if failed == [ ] then
      pkgs.runCommand "nixbmc-eval-tests" { passedCount = toString (builtins.length results); } ''
        echo "all $passedCount nixbmc eval tests passed"
        touch $out
      ''
    else
      throw ''
        nixbmc eval-tests FAILED (${toString (builtins.length failed)}/${toString (builtins.length results)}):
        ${report}
      '';

  ipmi-metrics-tests =
    if ipmiFailed == [ ] then
      pkgs.runCommand "nixbmc-ipmi-metrics-tests"
        {
          passedCount = toString (builtins.length ipmiResults);
        }
        ''
          echo "all $passedCount nixbmc ipmi-metrics tests passed"
          touch $out
        ''
    else
      throw ''
        nixbmc ipmi-metrics-tests FAILED (${toString (builtins.length ipmiFailed)}/${toString (builtins.length ipmiResults)}):
        ${ipmiReport}
      '';
}
