{
  flake.nixosModules.pipewire = {pkgs, ...}: {
    persistence.cache.directories = [
      ".local/state/wireplumber"
    ];

    environment.systemPackages = [pkgs.pavucontrol];

    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      # no 32-bit ALSA plugin: Steam is a Flatpak and enable32Bit is off; it pulled ~490 MiB of i686 libraries
      alsa.support32Bit = false;
      pulse.enable = true;

      configPackages = [pkgs.deepfilternet];
      extraLadspaPackages = [pkgs.deepfilternet];
      extraConfig = {
        pipewire = {
          "90-defaults" = {
            "context.properties" = {
              "clock.power-of-two-quantum" = true;
              "core.daemon" = true;
              "core.name" = "pipewire-0";
              "link.max-buffers" = 16;
              "settings.check-quantum" = true;

              # 48k: games/Discord are 48k, so no resampling on the hot path;
              # allowed-rates still lets an idle graph switch for hi-res files.
              "default.clock.rate" = 48000;
              "default.clock.allowed-rates" = [44100 48000 88200 96000 192000 352800 384000];
              # 512 = 10.7ms at 48k for apps that don't ask for a quantum (1024 was
              # 21ms). Raise it back if xruns return.
              "default.clock.quantum" = 512;
              # 32 let clients drag the graph under 1ms and xrun (crackle) under load.
              "default.clock.min-quantum" = 256;
              "default.clock.max-quantum" = 4096;
            };
            "stream.properties" = {
              "resample.quality" = 4;
            };
          };

          "90-disable-bell" = {
            "context.properties" = {
              "module.x11.bell" = false;
            };
          };
        };

        pipewire-pulse = {
          "90-defaults" = {
            "context.spa-libs" = {
              "audio.convert.*" = "audioconvert/libspa-audioconvert";
              "support.*" = "support/libspa-support";
            };

            "stream.properties" = {
              "resample.quality" = 4;
            };

            "pulse.properties" = {
              # No tcp:127.0.0.1:4713: it took no cookie, so any process on
              # the host network (most Flatpaks) could record the microphone.
              "server.address" = ["unix:native"];
            };
          };
        };

        # cooler denoising
        pipewire."99-input-denoising" = {
          "context.modules" = [
            {
              "name" = "libpipewire-module-filter-chain";
              "args" = {
                "node.description" = "DeepFilter Noise Cancelling Source";
                "media.name" = "DeepFilter Noise Cancelling Source";
                "filter.graph" = {
                  "nodes" = [
                    {
                      "type" = "ladspa";
                      "name" = "DeepFilter Mono";
                      "plugin" = "libdeep_filter_ladspa";
                      "label" = "deep_filter_mono";
                      "control" = {
                        "Attenuation Limit (dB)" = 100;
                      };
                    }
                  ];
                };
                "audio.rate" = 48000;
                "capture.props" = {
                  "node.name" = "deep_filter_mono_input";
                  "node.passive" = true;
                };
                "playback.props" = {
                  "node.name" = "deep_filter_mono_output";
                  "media.class" = "Audio/Source";
                };
              };
            }
          ];
        };
      };
    };
  };
}
