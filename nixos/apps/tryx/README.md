# nixos/apps/tryx

Control panel for the TRYX Panorama cooler display (`USB 18d1:2d04`), communicating over libusb CDC-ACM and ADB.

## Contents

| File | What it does |
| :--- | :--- |
| `check.py` | Offline self-check for `panel.py` wire framing, escaping, checksums, and config helpers. |
| `panel.py` | GTK4/Libadwaita control panel and background metric streamer for the cooler display. |

## See also

- [Development guide](../../../docs/development.md)
- [Repository guide](../../../docs/repo-guide.md)
