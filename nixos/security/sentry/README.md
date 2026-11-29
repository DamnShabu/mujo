# nixos/security/sentry

`mujo-sentry` monitors input timing, device hotplug, and PAM auth failures while the screen is locked with the data key in RAM, triggering `mujo-data-sleep` if an anomaly score crosses the threshold or after 10 minutes idle.

## Contents

| File | What it does |
| :--- | :--- |
| `check.py` | Offline self-check for `Scorer` against simulated human and script input. |
| `sentry.nix` | Defines `flake.nixosModules.security-sentry` and the hardened `mujo-sentry` systemd service. |
| `sentry.py` | `mujo-sentry` daemon implementing keystroke/mouse anomaly scoring and idle suspend. |

## See also

- [Security architecture](../../../docs/security-architecture.md)
- [Threat model](../../../docs/threat-model.md)
