{
  config,
  lib,
  pkgs,
  ...
}:
let
  network = "local-ai";
  radiancePort = 8000;
  radianceModels = "/var/lib/radiance/models";
  kokoroUrl = "http://kokoro:8880/webui";
  webuiData = "/var/lib/open-webui";
  searxngPort = 8080;
  searxngSocket = "/run/searx/http.sock";
  searxngProxyConfig = pkgs.writeText "searxng.Caddyfile" ''
    {
      admin off
      auto_https off
    }
    :${toString searxngPort} {
      basic_auth bcrypt {
        open-webui {$SEARXNG_PASSWORD_HASH}
      }
      reverse_proxy unix/${searxngSocket} {
        header_up -Authorization
      }
    }
  '';
  podman = lib.getExe config.virtualisation.podman.package;
  radianceConfig = import ./radiance.nix { inherit pkgs radiancePort; };
in
{
  imports = [ (import ./lifecycle.nix { inherit network podman; }) ];

  systemd = {
    services = {
      # On gaming, uWSGI only serves SearXNG and is pulled in by its proxy.
      uwsgi.wantedBy = lib.mkForce [ ];

      searxng = {
        requires = [ "uwsgi.service" ];
        after = [ "uwsgi.service" ];
      };

      open-webui = {
        # Copy into the existing private mount because the container cannot resolve host SOPS symlinks.
        serviceConfig.ExecStartPre = lib.mkBefore [
          "${pkgs.coreutils}/bin/install -m 0400 ${config.sops.secrets.comfyui-webui.path} ${webuiData}/.comfyui-password"
          "${pkgs.coreutils}/bin/install -m 0444 ${./comfyui-ca.crt} ${webuiData}/.comfyui-ca.crt"
        ];

        # Existing WebUI database settings take precedence over environment defaults.
        # Wait for migrations before updating settings and versioned model presets.
        postStart = ''
          ${lib.getExe pkgs.curl} --fail --silent --retry 30 --retry-all-errors --retry-delay 2 --max-time 3 --retry-max-time 120 http://127.0.0.1:3000/ready >/dev/null
          ${podman} exec -i open-webui sh -c '
            export WEBUI_SECRET_KEY="$(cat "$WEBUI_SECRET_KEY_FILE")"
            exec python -
          ' <<'PY'
          import asyncio
          import os
          from open_webui.models.config import Config
          from open_webui.models.models import ModelForm, Models

          async def configure():
              await Config.upsert({
                  "audio.tts.openai.api_base_url": "${kokoroUrl}",
                  "audio.tts.split_on": "paragraphs",
                  "web.search.enable": True,
                  "web.search.engine": "searxng",
                  "web.search.searxng_query_url": os.environ["SEARXNG_QUERY_URL"],
                  "chat.context_compaction.enable": True,
              })

              # WebUI resolves the threshold on the selected preset, not its base.
              for model_id in ("creative-12b", "impish-bloodmoon-12b", "bloodmoon-illustrated", "illustrated"):
                  model = await Models.get_model_by_id(model_id)
                  if not model or (model.base_model_id or model.id) != "creative-12b":
                      continue
                  data = model.model_dump()
                  if data["params"].get("compact_token_threshold") != 18000:
                      data["params"]["compact_token_threshold"] = 18000
                      await Models.update_model_by_id(model.id, ModelForm.model_validate(data))

          asyncio.run(configure())
          PY
        '';
      };
    };

    tmpfiles.rules = [
      "d ${radianceModels} 0750 root root -"
      "d ${webuiData} 0700 root root -"
    ];
  };

  sops = {
    secrets = {
      comfyui-webui = {
        sopsFile = ../../secrets/comfyui.yaml;
        key = "open_webui";
        restartUnits = [ "open-webui.service" ];
      };
    }
    //
      lib.mapAttrs
        (_: key: {
          sopsFile = ../../secrets/searxng.yaml;
          inherit key;
        })
        {
          searxng-password = "password";
          searxng-password-hash = "password_hash";
          searxng-secret-key = "secret_key";
        };

    templates = {
      "searxng-server.env" = {
        content = ''
          SEARXNG_SECRET=${config.sops.placeholder.searxng-secret-key}
        '';
        restartUnits = [
          "searx-init.service"
          "uwsgi.service"
        ];
      };
      "searxng-proxy.env" = {
        content = ''
          SEARXNG_PASSWORD_HASH=${config.sops.placeholder.searxng-password-hash}
        '';
        restartUnits = [ "searxng.service" ];
      };
      "searxng-webui.env" = {
        content = ''
          SEARXNG_QUERY_URL=http://open-webui:${config.sops.placeholder.searxng-password}@searxng:${toString searxngPort}/search
        '';
        restartUnits = [ "open-webui.service" ];
      };
    };
  };

  services.searx = {
    enable = true;
    configureUwsgi = true;
    environmentFile = config.sops.templates."searxng-server.env".path;
    settings = {
      server = {
        secret_key = "$SEARXNG_SECRET";
        limiter = false;
      };
      search.formats = [
        "html"
        "json"
      ];
    };
    # Only the authenticated proxy can reach the backend over HTTP.
    uwsgiConfig = {
      http-socket = searxngSocket;
      chmod-socket = "660";
      disable-logging = true;
    };
  };

  virtualisation.oci-containers = {
    backend = "podman";
    containers = lib.mapAttrs (_: container: container // { autoStart = false; }) {
      radiance = {
        serviceName = "radiance";
        # Radiance 2.10.1, including the gfx1201 kernels for the RX 9070 XT.
        image = "docker.io/stilldeadcode/radiance@sha256:50b818f14d8e54b01948386863575f2a17ca12cd9d0cc19d6ed13c1cdc3f5a85";
        networks = [ network ];
        devices = [
          "/dev/kfd"
          "/dev/dri"
        ];
        extraOptions = [ "--init" ];
        volumes = [
          "${radianceModels}:/models:ro"
          "${radianceConfig}:/etc/radiance.yaml:ro"
        ];
        cmd = [
          "--config"
          "/etc/radiance.yaml"
        ];
      };

      kokoro = {
        serviceName = "kokoro";
        image = "ghcr.io/remsky/kokoro-fastapi-cpu:v0.10.0@sha256:f54c5960c2b9387f6349080a9944f8bc7e8cdb98a4ef9238cb0b0f9ff9795f44";
        networks = [ network ];
        volumes = [ "${./audiobook.py}:/app/audiobook.py:ro" ];
        cmd = [
          "python"
          "-m"
          "uvicorn"
          "audiobook:app"
          "--host"
          "0.0.0.0"
          "--port"
          "8880"
          "--no-access-log"
        ];
      };

      searxng = {
        serviceName = "searxng";
        image = "docker.io/library/caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0";
        networks = [ network ];
        environmentFiles = [ config.sops.templates."searxng-proxy.env".path ];
        volumes = [
          "${searxngProxyConfig}:/etc/caddy/Caddyfile:ro"
          "/run/searx:/run/searx:ro"
        ];
      };

      open-webui = {
        serviceName = "open-webui";
        image = "ghcr.io/open-webui/open-webui:v0.14.0@sha256:91698f9fdb11b70a07db780f95a1d4dd06ffdfa36a0830424bb0ff4312e12c10";
        dependsOn = [
          "radiance"
          "searxng"
        ];
        networks = [ network ];
        ports = [ "127.0.0.1:3000:8080" ];
        volumes = [
          "${webuiData}:/app/backend/data"
          "${./director-playback.py}:/app/director-playback.py:ro"
        ];
        cmd = [
          "bash"
          "-ec"
          "python /app/director-playback.py && exec bash start.sh"
        ];
        environmentFiles = [ config.sops.templates."searxng-webui.env".path ];
        environment = {
          AUDIO_TTS_ENGINE = "openai";
          AUDIO_TTS_MODEL = "kokoro";
          AUDIO_TTS_OPENAI_API_BASE_URL = kokoroUrl;
          AUDIO_TTS_SPLIT_ON = "paragraphs";
          AUDIO_TTS_VOICE = "bf_emma";
          ENABLE_OLLAMA_API = "false";
          ENABLE_SIGNUP = "false";
          ENABLE_WEB_SEARCH = "true";
          OPENAI_API_BASE_URL = "http://radiance:${toString radiancePort}/v1";
          WEB_SEARCH_ENGINE = "searxng";
          WEBUI_AUTH = "true";
          WEBUI_SECRET_KEY_FILE = "/app/backend/data/.webui_secret_key";
        };
      };
    };
  };
}
