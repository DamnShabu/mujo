{
  # Strip identifying metadata (EXIF GPS and camera serials, PDF authors,
  # office-document revision history, audio/video tags) before a file leaves
  # the machine. mat2 writes a scrubbed copy next to the original
  # (photo.cleaned.jpg) and never touches the original, so nothing is lost if a
  # format comes out wrong. `exiftool FILE` shows what a file still carries.
  #
  #   mujo-scrub FILE...           from a terminal
  #   Open With > Remove metadata  from any file manager
  flake.nixosModules.metadata-scrub = {pkgs, ...}: let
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
    environment.systemPackages = [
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
