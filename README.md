# nixbmc

Declarative baseboard management controller (BMC) tooling. The flake exposes a
platform-neutral option schema plus two backends: a NixOS module that installs
`ipmitool` and/or `flashrom` into `environment.systemPackages` (and, optionally,
the in-band IPMI kernel modules), and an Arch/system-manager module that
publishes the same selection as pacman package names for a consumer's own
reconciler. It also re-exports the `cspd-codec` package from the separate
`cspd` flake.

The module never stores a BMC address, credential or transport setting. With
`ipmitool.inBand = true` it expects the host's own `/dev/ipmi0`; with
`inBand = false` it only puts the binary on `$PATH` for an out-of-band client,
which supplies `-H`/`-U`/`-P` itself. A Redfish/HTTPS client is out of scope.

The clean-room browser KVM viewer for AMI MegaRAC-family BMCs lives in the
separate `corbet-libre/cspd` repository, which this flake consumes as an input.
Its codec is written; the other client layers and the proxy are not. This
repository contains no KVM client code and no `nixosModules.kvm` output.

## Flake outputs

The flake supports `x86_64-linux` and `aarch64-linux`.

| Output | Source | Purpose |
|---|---|---|
| `nixosModules.nixbmc` | `modules/nixbmc.nix` | Platform-neutral `nixbmc.*` option schema. Installs nothing by itself. |
| `nixosModules.default` | `modules/nixos.nix` | NixOS backend: `environment.systemPackages` and `boot.kernelModules`. Imports the option schema. |
| `nixosModules.ipmiMetrics` | `modules/ipmi-metrics.nix` | NixOS Option: in-band IPMI sensors and event-log textfile metrics writer (see below). Inert unless `nixbmc.ipmiMetrics.enable` is set; also imported, inert by default, by `nixosModules.default`. |
| `systemManagerModules.nixbmc` | `modules/arch.nix` | Arch/system-manager backend: publishes `archPackages`/`aurPackages`. Installs nothing. |
| `systemManagerModules.default` | `modules/arch.nix` | Same module as `systemManagerModules.nixbmc`. |
| `packages.<system>.cspd-codec` | `cspd.packages.<system>.cspd-codec` | Re-export of the codec package from the `cspd` input. |
| `checks.<system>.eval-tests` | `checks/default.nix` | Evaluation checks for the `nixbmc` option surface (see below). |
| `checks.<system>.ipmi-metrics-tests` | `checks/default.nix` | Evaluation checks for `nixbmc.ipmiMetrics` (see below). |
| `formatter.<system>` | `pkgs.nixfmt-rfc-style` | Formatter for `nix fmt`. |

### NixOS, host with a local BMC

```nix
# flake.nix (consumer side)
{
  inputs.nixbmc.url = "git+https://git.corbet.ch/corbet-nix/nixbmc-corbet-ch?allRefs=1";

  outputs = { self, nixpkgs, nixbmc, ... }: {
    nixosConfigurations.host-a = nixpkgs.lib.nixosSystem {
      modules = [ nixbmc.nixosModules.default ./configuration.nix ];
    };
  };
}
```

```nix
# configuration.nix
nixbmc.enable = true;
nixbmc.ipmitool.enable = true;  # ipmitool, plus ipmi_devintf/ipmi_si because inBand defaults to true
nixbmc.flashrom.enable = true;  # SPI NOR read/write with an external programmer
```

### NixOS, out-of-band client only

A host with no BMC of its own installs the binary and no kernel module:

```nix
nixbmc.enable = true;
nixbmc.ipmitool.enable = true;
nixbmc.ipmitool.inBand = false;
```

### Arch / system-manager

```nix
# flake.nix (consumer side)
systemConfigs.host-b = system-manager.lib.makeSystemConfig {
  modules = [ nixbmc.systemManagerModules.default ./configuration.nix ];
};
```

```nix
# configuration.nix
nixbmc.enable = true;
nixbmc.ipmitool.enable = true;
nixbmc.ipmitool.inBand = false;  # required on this backend; true raises an eval-time assertion
```

On this backend the package list is published for the host's reconciler, for
example `nixarch.packages.pacman = config.nixbmc.archPackages;`.

## Options

All options are declared in `modules/nixbmc.nix`. Types, defaults and
read-only status are taken from the declarations.

### `nixbmc`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixbmc.enable` | boolean | `false` | Top-level gate. Nothing is installed or published unless this is true. |

### `nixbmc.ipmitool`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixbmc.ipmitool.enable` | boolean | `false` | Put `ipmitool` on `$PATH`. |
| `nixbmc.ipmitool.inBand` | boolean | `true` | `true` (on NixOS) also loads `ipmi_devintf` and `ipmi_si` for a local `/dev/ipmi0`; `false` installs the binary only, for an out-of-band client of another machine's BMC. Ignored when `ipmitool.enable` is false. |

### `nixbmc.flashrom`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixbmc.flashrom.enable` | boolean | `false` | Put `flashrom` on `$PATH` for SPI NOR access with an external programmer (for example a CH341A with a SOIC-8 clip). |

### Computed outputs

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixbmc.archPackages` | list of strings, read-only | computed; `[ ]` when nothing is enabled | Enabled tools as pacman package names (`"ipmitool"`, `"flashrom"`), in that order. |
| `nixbmc.aurPackages` | list of strings, read-only | `[ ]` | Always empty; `ipmitool` and `flashrom` are official-repository packages. Kept for shape-consistency with sibling modules. |

## Backend behaviour

`modules/nixos.nix` imports the option schema and, when `nixbmc.enable` is true,
adds `pkgs.ipmitool` and/or `pkgs.flashrom` to `environment.systemPackages` and,
when both `ipmitool.enable` and `ipmitool.inBand` are true, sets
`boot.kernelModules = [ "ipmi_devintf" "ipmi_si" ]`. It has no assertions.

`modules/arch.nix` imports the option schema and sets nothing NixOS-specific,
because `boot.kernelModules` does not exist on the system-manager plane. It adds
an assertion that fails evaluation when `enable`, `ipmitool.enable` and
`ipmitool.inBand` are all true, so the in-band default cannot silently do
nothing. The resolved `archPackages`/`aurPackages` are always published.

The sub-tool flags are independent: enabling one tool does not install the
other.

### IPMI textfile metrics (`nixbmc.ipmiMetrics`)

`modules/ipmi-metrics.nix` declares a systemd service that periodically
collects the host's own BMC sensors and event-log fill level and writes them
as node_exporter textfile metrics (`ipmi.prom`, atomically) for the textfile
collector. It opens no listening socket and adds no Prometheus scrape job.
Exactly one writer must be chosen: a published release package, or a script.
This repository contains no program code; the writer is supplied by the
consumer.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixbmc.ipmiMetrics.enable` | boolean | `false` | Enable the `ipmi-metrics` systemd service. |
| `nixbmc.ipmiMetrics.package` | null or package | `null` | Published executable package invoked as `<exe> <subcommand...> loop <textfileDir> <intervalSeconds>`, with `ipmitool` on `PATH`. Mutually exclusive with `script`. |
| `nixbmc.ipmiMetrics.subcommand` | list of strings | `[ "metrics" ]` | Tokens between the package executable and `loop ...`; set to `[ ]` if the binary accepts `loop` directly. Ignored when `script` is set. |
| `nixbmc.ipmiMetrics.script` | null or path | `null` | Path to a bash script accepting `loop <DIR> <INTERVAL>`, wrapped with `writeShellApplication` (`coreutils`, `gawk`, `ipmitool` on `PATH`). Mutually exclusive with `package`. |
| `nixbmc.ipmiMetrics.textfileDir` | string | `"/var/lib/node-exporter-textfile"` | Directory where `ipmi.prom` is written. Must be a non-empty absolute path. |
| `nixbmc.ipmiMetrics.intervalSeconds` | positive int | `60` | Seconds between collection passes. |
| `nixbmc.ipmiMetrics.restartSec` | positive int | `30` | Systemd `RestartSec` in seconds. |
| `nixbmc.ipmiMetrics.nice` | int | `10` | Systemd `Nice` scheduling priority. |
| `nixbmc.ipmiMetrics.ipmitoolPackage` | package | `pkgs.ipmitool` | `ipmitool` package placed on `PATH` for the writer. |

```nix
# Released package mode (the default subcommand is [ "metrics" ]):
nixbmc.ipmiMetrics = {
  enable = true;
  package = pkgs.cbmc;          # e.g. a released BMC metrics binary
  # subcommand = [ ];           # uncomment if it accepts `loop` directly
};

# Script mode (during migration, or with a released script):
nixbmc.ipmiMetrics = {
  enable = true;
  script = ./ipmi-metrics.sh;   # accepts `loop <DIR> <INTERVAL>`
};
```

The service waits for `textfileDir` to exist (`ConditionPathIsDirectory`,
after `systemd-tmpfiles-setup.service`), restarts always after `restartSec`,
and runs sandboxed (`ProtectSystem = "strict"` with only `textfileDir`
writable, `ProtectHome`, `PrivateTmp`, `NoNewPrivileges`). Its gate is
independent of the top-level `nixbmc.enable`: importing
`nixosModules.default` changes nothing until `nixbmc.ipmiMetrics.enable` is
set. As an upstream open-source alternative for hosts that prefer a
pull-based HTTP exporter, nixpkgs provides `services.prometheus.exporters.ipmi`
(backed by `prometheus-ipmi-exporter` over FreeIPMI).

## Checks and tests

`checks.<system>` contains two attributes, `eval-tests` and
`ipmi-metrics-tests`, built in `checks/default.nix`. It does not boot a system. It composes each module with a
hand-written `lib.evalModules` stub (a NixOS-shaped stub with
`environment.systemPackages` and `boot.kernelModules`, and an Arch-shaped stub
with `assertions`) and evaluates 17 named checks:

- NixOS: disabled by default produces no packages and no kernel modules;
  `enable = true` with both tools off is a no-op; a sub-tool enabled without the
  top-level gate is a no-op.
- NixOS `ipmitool`: `inBand` at its default and explicitly `true` both produce
  `[ ipmitool ]` plus `[ "ipmi_devintf" "ipmi_si" ]`; `inBand = false` produces
  `[ ipmitool ]` and no kernel modules.
- NixOS `flashrom`: produces `[ flashrom ]` and no kernel modules; both tools
  together produce both packages and only the IPMI kernel modules.
- `archPackages`: empty when disabled, `[ "ipmitool" ]` or `[ "flashrom" ]`
  when the corresponding tool is enabled, `[ "ipmitool" "flashrom" ]` for both.
- `aurPackages`: always empty, configured and unconfigured.
- Arch: disabled by default gives no failed assertions and an empty
  `archPackages`; `ipmitool.enable` with `inBand` at its default fails exactly
  one assertion; `inBand = false` and `flashrom.enable` alone fail none and
  publish the expected package names; the assertion is suppressed when the
  top-level `enable` is false.

`ipmi-metrics-tests` evaluates 10 named checks against the same stub shape:
disabled by default produces no unit and no failed assertions; enabling with
neither writer, or with both, fails exactly one assertion; a relative
`textfileDir` fails exactly one assertion; script mode produces the exact
unit with an empty service `path` and a `loop` ExecStart; package mode puts
`ipmitool` on `path` and builds the exact ExecStart (default and custom
subcommand, directory, interval, `RestartSec` and `Nice`); the unit appears
identically through `nixosModules.default` with `nixbmc.enable` false or
true; and the Arch backend remains free of any `systemd.services` write.

If every check passes, `eval-tests` and `ipmi-metrics-tests` are each a
`runCommand` derivation that echoes the number of checks and creates `$out`.
If any check fails, the attribute throws during evaluation with the name and
detail of each failure. The checks are therefore forced when `nix flake
check` instantiates `checks.<system>`.

CI is driven by `.ci/ccid.toml` through the shared `ccid` runner
(`.ci/run-cached.sh`). The `verify` job selects `native` and `list` on push to
`main`, pull requests and manual dispatch; the `heavy` job selects
`all-systems` and runs only on manual dispatch. Rendered Forgejo workflows live
in `.forgejo/workflows/`.

The `cspd` codec has no tests in this repository.

## Repository layout

| Path | Purpose |
|---|---|
| `flake.nix` | Inputs and outputs listed above. |
| `modules/nixbmc.nix` | Option schema and `archPackages`/`aurPackages` resolution. Installs nothing. |
| `modules/nixos.nix` | NixOS backend: `environment.systemPackages` and `boot.kernelModules`. |
| `modules/arch.nix` | Arch/system-manager backend: publishes the package lists and asserts against `inBand = true`. |
| `modules/ipmi-metrics.nix` | NixOS module: `nixbmc.ipmiMetrics` in-band IPMI sensors and event-log textfile metrics writer. |
| `checks/default.nix` | The 17 evaluation checks behind `checks.<system>.eval-tests` and the `checks.<system>.ipmi-metrics-tests` checks. |
| `studies/` | Written-up findings; see [`studies/README.md`](studies/README.md). Includes an AST2500 display/capture resolution study relevant to the `cspd` viewer. |
| `.ci/`, `.forgejo/` | ccid check selection and the generated workflow files. |

## Integration with sibling repositories

- Flake inputs: `nixpkgs` (used only by `checks/` and `formatter`, never
  imposed on consumers) and `cspd`, the separate browser KVM viewer client.
- No sibling `nix*` repository is a flake input of this one.
- No sibling `nix*` repository lists this repository as a flake input (as of
  this revision), and this repository declares no `flake.nix` dependency on
  one.
- The Arch backend publishes `archPackages`/`aurPackages` rather than
  installing anything, so a consumer's reconciler (for example a `nixarch`
  pacman module) can consume the lists directly.

## Licence

Outbound licence is `MIT OR Apache-2.0`. See `LICENSE-MIT` and `LICENSE-APACHE`; every source file carries `SPDX-License-Identifier: MIT OR Apache-2.0`.
