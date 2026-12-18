{ pkgs, ... }:
let
  python = pkgs.python3.override {
    packageOverrides = self: _: {
      torch = self.torch-bin;
      torchvision = self.torchvision-bin;
    };
  };
  comfy = pkgs.comfyui.override {
    python3 = python;
    extraPackages = ps: [
      ps.gguf
      ps.protobuf
    ];
  };
  gguf = pkgs.fetchzip {
    url = "https://codeload.github.com/city96/ComfyUI-GGUF/tar.gz/6ea2651e7df66d7585f6ffee804b20e92fb38b8a";
    extension = "tar.gz";
    sha256 = "1x866w03is9nkaagzj5zxj849jcbbi1788aw4wywlk2k1ir1x77x";
  };
  model =
    path: sha256:
    pkgs.fetchurl {
      url = "https://huggingface.co/${path}";
      inherit sha256;
    };
  # Q3 leaves room for dequantization and activations during 512x512 sampling on the A2000.
  chroma = model "silveroxides/Chroma1-HD-GGUF/resolve/d3b77bf4eb5b84c0b50e9a1e83f6e8074ed85f82/Chroma1-HD-Q3_K_S.gguf" "a10e178f122213efa49d6c6ad3564b891adf756db61e3a62f9eaa73b4e70d14f";
  encoder = model "city96/t5-v1_1-xxl-encoder-gguf/resolve/005a6ea51a7d0b84d677b3e633bb52a8c85a83d9/t5-v1_1-xxl-encoder-Q4_K_M.gguf" "6be2b0b7e2de7cf2919340c88cb802a103a997ce46c53131cec91958c1db1af4";
  vae = model "Comfy-Org/Lumina_Image_2.0_Repackaged/resolve/5b072540ef86570fecb8249c505f23d5bdeb88cd/split_files/vae/ae.safetensors" "afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38";
  base = "/var/lib/comfyui";
  proxy = pkgs.writeText "Caddyfile" ''
    {
      admin off
      auto_https disable_redirects
      skip_install_trust
    }
    https://ash.cbannister.casa:8188 {
      tls internal
      @other not remote_ip 10.1.2.16
      respond @other 403
      basic_auth {
        open-webui $2a$14$Ddm4kWH7rrt3Tzf2wa5eCuUNKbhlQ3/0wv8XiXg.T7gGcW1Qj7E7m
      }
      reverse_proxy 127.0.0.1:8189 {
        header_up -Authorization
      }
    }
    https://comfyui.cbannister.xyz:8443 {
      tls internal {
        client_auth {
          mode require_and_verify
          trust_pool file {
            pem_file ${./comfyui-client-ca.crt}
          }
        }
      }
      reverse_proxy 127.0.0.1:8189 {
        header_up -Cookie
        header_up -Authorization
      }
    }
  '';
in
{
  systemd.services.comfyui = {
    wantedBy = [ "multi-user.target" ];
    environment.HOME = base;
    preStart = ''
      mkdir -p custom_nodes models/{diffusion_models,text_encoders,vae}
      ln -sfn ${gguf} custom_nodes/ComfyUI-GGUF
      ln -sfn ${chroma} models/diffusion_models/chroma.gguf
      ln -sfn ${encoder} models/text_encoders/t5.gguf
      ln -sfn ${vae} models/vae/ae.safetensors
    '';
    serviceConfig = {
      DynamicUser = true;
      SupplementaryGroups = [
        "video"
        "render"
      ];
      StateDirectory = "comfyui";
      WorkingDirectory = base;
      ExecStart = "${comfy}/bin/comfyui --base-directory ${base} --listen 127.0.0.1 --port 8189 --disable-dynamic-vram --lowvram --disable-smart-memory --cpu-vae --disable-auto-launch --disable-metadata --offline --cache-none";
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
      Restart = "on-failure";
      RestartSec = 30;
    };
  };

  systemd.services.comfyui-proxy = {
    wantedBy = [ "multi-user.target" ];
    after = [ "comfyui.service" ];
    environment.XDG_DATA_HOME = "/var/lib/comfyui-proxy";
    environment.XDG_CONFIG_HOME = "/var/lib/comfyui-proxy";
    serviceConfig = {
      DynamicUser = true;
      StateDirectory = "comfyui-proxy";
      StateDirectoryMode = "0700";
      ExecStart = "${pkgs.caddy}/bin/caddy run --config ${proxy} --adapter caddyfile";
      # Envoy reaches Ash from the native pod network. Only gaming uses Basic auth.
      IPAddressDeny = "any";
      IPAddressAllow = [
        "localhost"
        "10.1.2.16"
        "172.20.0.0/16"
      ];
      Restart = "on-failure";
      RestartSec = 30;
    };
  };
}
