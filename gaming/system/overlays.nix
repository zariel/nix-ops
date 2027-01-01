{
  # FIXME: Remove this local override after testing Ghostty's shared OpenGL draw target.
  nixpkgs.overlays = [
    (_final: prev: {
      ghostty =
        let
          src = builtins.fetchGit {
            url = "file:///home/chris/repos/ghostty";
            rev = "06cccfeb813f56a53b12c4806ad773c218c81346";
            allRefs = true;
          };
        in
        prev.callPackage "${src}/nix/package.nix" {
          optimize = "fast";
          revision = src.shortRev;
        };
    })
    # platformio-core pins marshmallow 3.26.1, which needs flit-core < 4, through
    # python3.override. Ignoring that override gives it the stock Python set.
    # FIXME: Remove once nixpkgs-unstable includes NixOS/nixpkgs#607168.
    (_final: prev: {
      platformio-core = prev.platformio-core.override {
        python3 = prev.python3 // {
          override = _: prev.python3;
        };
      };
    })
    # FIXME: Remove once nixpkgs-unstable includes NixOS/nixpkgs#607236.
    (_final: prev: {
      gnustep-base = prev.gnustep-base.overrideAttrs (old: {
        patches = old.patches ++ [
          (prev.fetchpatch {
            url = "https://github.com/gnustep/libs-base/commit/bace6f54fd5fb882cb3adc79c87cc82d5c6d9c70.patch";
            hash = "sha256-+dYOpMulyB2A4O2yILrE0EhrerEmhmN1jY4xwgdxcYo=";
          })
          (prev.fetchpatch {
            url = "https://github.com/gnustep/libs-base/commit/4a61eee44f537e5f83f68d447c29a6e5b6e40fdc.patch";
            hash = "sha256-f3v4JxHnUnIoyfecXx4B051OKyWXLLpHrUZbP9N4WYI=";
          })
        ];
      });
    })
    # Backport the MediaInfoLib 26.12 fix for libzen's BufferUnderRun accessor.
    # FIXME: Remove once nixpkgs includes MediaInfoLib 26.12.
    (_final: prev: {
      libmediainfo = prev.libmediainfo.overrideAttrs (old: {
        postPatch =
          old.postPatch
          + prev.lib.optionalString (old.version == "26.10" && prev.libzen.version == "0.4.42") ''
            substituteInPlace ../../../Source/MediaInfo/Video/File_Ffv1.cpp \
              --replace-fail 'BS->BufferUnderRun ||' 'BS->BufferUnderRun() ||'
          '';
      });
    })
    # zmk-studio locks bluer 0.16.1, which relies on never-type fallback that
    # current rustc rejects. Patch the vendored crate with bluer's own fix.
    # FIXME: Remove once zmk-studio locks bluer 0.17.4 or later.
    (_final: prev: {
      zmk-studio = prev.zmk-studio.overrideAttrs (old: {
        postPatch = old.postPatch + ''
          patch -d "$cargoDepsCopy"/source-registry-0/bluer-0.16.1 -p1 < ${
            prev.fetchpatch {
              url = "https://github.com/bluez/bluer/commit/dc03776df95813cf9409320a41c7e8775690ccce.patch";
              relative = "bluer";
              hash = "sha256-iGDTs9bo4NNKl3Xx8wrJH+9m7hBamACPThUOJTc3Je4=";
            }
          }
        '';
      });
    })
  ];
}
