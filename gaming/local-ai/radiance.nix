{ pkgs, radiancePort }:
let
  mistralNemo = {
    # Reserve a full context on the shared GPU. Automatic placement can
    # advertise the full window while backing only part of the KV cache.
    placement = "layer_offload";
    host-pool-mib = 3072;
    max-num-seqs = 1;
    max-num-batched-tokens = 2048;
    kv-cache-dtype = "i8";
  };
  creative = mistralNemo // {
    model = "/models/creative-12b-iq8r.rad";
    max-model-len = 24576;
  };
in
(pkgs.formats.yaml { }).generate "radiance.yaml" {
  server = {
    host = "0.0.0.0";
    port = radiancePort;
  };
  memory.gpu-headroom-mib = 512;
  scheduler = {
    load-timeout = "300s";
    max-in-flight = 1;
  };
  defaults = {
    preload = false;
    park = "unload";
    ttl = "5m";
    tp = 1;
  };
  models = {
    minicpm5-2b = {
      model = "/models/minicpm5-2b-iq8r.rad";
      max-num-seqs = 1;
      max-model-len = 8192;
      kv-cache-dtype = "i8";
    };
    creative-12b = creative;
    # Manual compaction resends the history plus summarisation instructions.
    creative-recovery = creative // {
      max-model-len = 28672;
      # Leave room for the next turn when switching back to the normal profile.
      max-tokens-cap = 1536;
    };
    persona-maker-12b = mistralNemo // {
      model = "/models/persona-maker-12b-iq8r.rad";
      # The fine-tune supports 16K despite the base model's 128K metadata.
      max-model-len = 16384;
    };
    sdxl = {
      model = "/models/sdxl.rad";
      max-num-seqs = 2;
    };
    breeze-tts2.model = "/models/breeze-tts2-bf16.rad";
  };
  # All models share the workstation GPU and only one should hold its weights.
  groups.inference.exclusive = [
    "minicpm5-2b"
    "creative-12b"
    "creative-recovery"
    "persona-maker-12b"
    "sdxl"
    "breeze-tts2"
  ];
}
