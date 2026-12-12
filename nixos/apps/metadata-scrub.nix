{
  # Strip identifying metadata (EXIF GPS and camera serials, PDF authors,
  # office-document revision history, audio/video tags) before a file leaves
  # the machine. mat2 writes a scrubbed copy next to the original
  # (photo.cleaned.jpg) and never touches the original, so nothing is lost if a
  # format comes out wrong. `exiftool FILE` shows what a file still carries.
  #
  #   mujo-scrub FILE...           from a terminal
  #   Open With > Remove metadata  from any file manager
  #   copy a file (Ctrl+C)         automatic, see below
  #
  # Automatic: a clipboard watcher. When files are copied (text/uri-list on the
  # clipboard, which is what a file manager's Copy puts there), it scrubs a copy
  # of each into $XDG_RUNTIME_DIR/mujo-scrubbed (RAM, gone at logout, pruned
  # after 6 h) and swaps the clipboard for those copies, so pasting into a
  # browser upload, a chat or a mail sends the clean file. Originals are never
  # touched. Not covered: drag and drop (Wayland hands the drop straight to the
  # target, nothing in between can rewrite it), browser "Choose file" dialogs,
  # and raw image data copied from an app. Pasting back into the file manager
  # also gives the clean copy: `mujo-scrub-clipboard off` pauses it.
  flake.nixosModules.metadata-scrub = {
    config,
    lib,
    pkgs,
    ...
  }: let
    clipboardHandler = pkgs.writers.writePython3Bin "mujo-scrub-clipboard-handle" {flakeIgnore = ["E501"];} ''
      import os
      import shutil
      import subprocess
      import sys
      import time
      import uuid
      from urllib.parse import quote, unquote, urlparse

      WL_PASTE = "${pkgs.wl-clipboard}/bin/wl-paste"
      WL_COPY = "${pkgs.wl-clipboard}/bin/wl-copy"
      MAT2 = "${lib.getExe pkgs.mat2}"
      NOTIFY = "${pkgs.libnotify}/bin/notify-send"

      MAX_BYTES = 256 * 1024 * 1024
      KEEP_SECONDS = 6 * 3600
      EXTS = {
          ".jpg", ".jpeg", ".png", ".webp", ".tif", ".tiff", ".heic", ".gif",
          ".svg", ".bmp", ".ppm", ".pdf", ".odt", ".ods", ".odp", ".odg",
          ".docx", ".xlsx", ".pptx", ".epub", ".mp3", ".flac", ".ogg", ".opus",
          ".wav", ".aiff", ".mp4", ".m4a", ".mkv", ".webm", ".avi", ".mov",
      }


      def out_dir():
          base = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
          d = os.path.join(base, "mujo-scrubbed")
          os.makedirs(d, mode=0o700, exist_ok=True)
          return d


      def prune(d):
          now = time.time()
          for name in os.listdir(d):
              p = os.path.join(d, name)
              try:
                  if now - os.path.getmtime(p) > KEEP_SECONDS:
                      shutil.rmtree(p, ignore_errors=True)
              except OSError:
                  pass


      def scrub(path, d):
          """Return the path of a scrubbed copy, or None to pass the original on."""
          if not os.path.isfile(path) or os.path.splitext(path)[1].lower() not in EXTS:
              return None
          if os.path.getsize(path) > MAX_BYTES:
              return None
          sub = os.path.join(d, uuid.uuid4().hex)
          os.mkdir(sub, 0o700)
          dst = os.path.join(sub, os.path.basename(path))
          shutil.copyfile(path, dst)
          r = subprocess.run([MAT2, "--inplace", "--", dst],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
          if r.returncode != 0:
              shutil.rmtree(sub, ignore_errors=True)
              return None
          return dst


      def main():
          # wl-paste --watch hands over the new selection on stdin; drain it so the
          # watcher never sees a broken pipe.
          try:
              sys.stdin.buffer.read()
          except OSError:
              pass
          types = subprocess.run([WL_PASTE, "--list-types"], capture_output=True,
                                 text=True).stdout.split()
          if "text/uri-list" not in types:
              return
          raw = subprocess.run([WL_PASTE, "--no-newline", "--type", "text/uri-list"],
                               capture_output=True, text=True).stdout
          d = out_dir()
          uris = [u for u in raw.splitlines() if u and not u.startswith("#")]
          paths = []
          for u in uris:
              p = urlparse(u)
              paths.append(unquote(p.path) if p.scheme == "file" else None)
          # Our own replacement coming back round: nothing to do.
          if any(p and p.startswith(d + os.sep) for p in paths):
              return
          prune(d)
          out, done = [], 0
          for u, p in zip(uris, paths):
              clean = scrub(p, d) if p else None
              if clean:
                  out.append("file://" + quote(clean))
                  done += 1
              else:
                  out.append(u)
          if not done:
              return
          subprocess.run([WL_COPY, "--type", "text/uri-list"],
                         input="\r\n".join(out) + "\r\n", text=True)
          subprocess.run([NOTIFY, "-a", "Metadata", "-t", "2500", "Metadata removed",
                          f"{done} copied file(s) will paste without metadata."],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


      main()
    '';
    clipboardToggle = pkgs.writeShellApplication {
      name = "mujo-scrub-clipboard";
      text = ''
        case "''${1:-}" in
          on) systemctl --user start mujo-scrub-clipboard.service ;;
          off) systemctl --user stop mujo-scrub-clipboard.service ;;
          status) systemctl --user is-active mujo-scrub-clipboard.service ;;
          *)
            echo "usage: mujo-scrub-clipboard on|off|status" >&2
            exit 2
            ;;
        esac
      '';
    };
    scrub = pkgs.writeShellApplication {
      name = "mujo-scrub";
      runtimeInputs = [pkgs.mat2 pkgs.libnotify];
      text = ''
        if [ "$#" -eq 0 ]; then
          echo "usage: mujo-scrub FILE..." >&2
          exit 2
        fi
        ok=0
        failed=()
        for f in "$@"; do
          if mat2 -- "$f" >/dev/null 2>&1; then
            ok=$((ok + 1))
          else
            failed+=("$(basename -- "$f")")
          fi
        done
        msg="$ok file(s) scrubbed: saved as NAME.cleaned.EXT beside the original."
        if [ "''${#failed[@]}" -gt 0 ]; then
          msg="$msg Not supported or failed: ''${failed[*]}"
        fi
        echo "$msg"
        if [ -n "''${WAYLAND_DISPLAY:-}" ]; then
          notify-send -a "Metadata" "Remove metadata" "$msg" || true
        fi
        [ "''${#failed[@]}" -eq 0 ]
      '';
    };
  in {
    options.security.mujo.privacy.scrubClipboard = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Scrub metadata from files copied to the clipboard (see the comment above).";
    };

    config.systemd.user.services.mujo-scrub-clipboard = lib.mkIf config.security.mujo.privacy.scrubClipboard {
      description = "Remove metadata from files copied to the clipboard";
      wantedBy = ["graphical-session.target"];
      partOf = ["graphical-session.target"];
      after = ["graphical-session.target"];
      serviceConfig = {
        ExecStart = "${pkgs.wl-clipboard}/bin/wl-paste --watch ${lib.getExe clipboardHandler}";
        # A watcher started under the lock screen exits at once (data-lock.nix).
        Restart = "always";
        RestartSec = 3;
      };
    };

    config.environment.systemPackages = [
      clipboardToggle
      scrub
      pkgs.mat2
      pkgs.exiftool
      (pkgs.makeDesktopItem {
        name = "mujo-scrub";
        desktopName = "Remove metadata";
        comment = "Save a copy without location, camera, author and editing metadata";
        exec = "mujo-scrub %F";
        icon = "edit-clear";
        noDisplay = true;
        mimeTypes = [
          "image/jpeg"
          "image/png"
          "image/webp"
          "image/tiff"
          "image/heic"
          "image/gif"
          "image/svg+xml"
          "application/pdf"
          "application/vnd.oasis.opendocument.text"
          "application/vnd.oasis.opendocument.spreadsheet"
          "application/vnd.oasis.opendocument.presentation"
          "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
          "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
          "application/vnd.openxmlformats-officedocument.presentationml.presentation"
          "application/epub+zip"
          "audio/mpeg"
          "audio/flac"
          "audio/ogg"
          "audio/x-wav"
          "video/mp4"
          "video/x-matroska"
          "video/webm"
          "application/zip"
        ];
      })
    ];
  };
}
