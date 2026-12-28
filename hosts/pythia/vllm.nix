# Target hardware: three NVIDIA RTX PRO 6000 Blackwell, 96 GB GDDR7 each.
# Qwen3.8 owns the two Workstation Editions, while the embedding, reranking,
# OCR and auxiliary models share the Max-Q through their own
# `gpu-memory-utilization`, which sum to 0.95.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  # The cards by index in PCI bus order, see README: the Workstation Editions
  # at PCI 11:00.0 and F1:00.0, and the Max-Q at 21:00.0, which the
  # embedding, reranking, OCR, auxiliary and decision models share.
  gpus = {
    ws0 = "0";
    maxq = "1";
    ws1 = "2";
  };
  imgSize = 2048;
  # Enough detail for captions at a fraction of the tokens.
  auxImgSize = 1536;
  # Frames sampled from a video, and their size.
  videoFrames = 64;
  videoSize = 640;
  # The official repository's tokenizer, which every quantization shares, keeps
  # detection independent of the checkpoint served.
  tokenizer = "Qwen/Qwen3.8-27B";
  # The settings of the embedding and reranking models, which score a prompt
  # in one prefill and so gain little from CUDA graphs, which fault their
  # engines under sustained load on sm_120 (Xid 43). Their weights stay in
  # full precision, since fp8 would save under 1 GB and barely speed up their
  # small matrices.
  # https://github.com/vllm-project/vllm/issues/54331
  pooling = {
    runner = "pooling";
    enforce-eager = true;
  };
  # Shared by the generating worker and its detector.
  watermark.settings = {
    # The algorithm that supports speculative decoding.
    algorithm = "dual_key_gumbel";
    # Gumbel is deterministic per context, so unmarked prompt contexts let retries vary.
    deduplicate_contexts = "all";
    # Overrides requests opting out with `watermarking: false`.
    enforce = true;
  };
in
lib.mkIf config.custom.enableNvidia {
  # Leaves host memory to the pinned KV offloading of Qwen3.8 below (32 GiB).
  boot.extraModprobeConfig = "options zfs zfs_arc_max=${toString (32 * 1024 * 1024 * 1024)}";

  # Caps the spikes of the cards, one of which dropped off the bus under load
  # (Xid 79, PCIe surprise down), at little cost to decoding, which memory
  # bandwidth bounds. The clocks stay below the rated boost of 2617 MHz, or
  # 2280 MHz for the Max-Q, which keeps its default power limit of 300 W.
  # Their floor, the base clock (`tdp`, which `nvidia-smi` accepts only on its
  # own), keeps the cards out of their idle states and shrinks their load steps.
  # After any load, it holds the memory of the Workstation cards at full clock
  # (P1, about 65 W idle each, against 15 W in P8), while the Max-Q idles in P5.
  custom.nvidiaSmi = {
    "00000000:11:00.0" = {
      power-limit = 450;
      lock-gpu-clocks = "1600,2400";
    };
    "00000000:21:00.0".lock-gpu-clocks = "1000,2100";
    "00000000:F1:00.0" = {
      power-limit = 450;
      lock-gpu-clocks = "1600,2400";
    };
  };

  # Models on the Max-Q start one at a time, in parallel to Qwen3.8.
  services.llmhop.gpus = lib.mapAttrs (_: id: {
    vendor = "nvidia";
    inherit id;
  }) gpus;

  services.llmhop.vllm = {
    enable = true;

    # https://docs.vllm.ai/en/stable/cli/serve/
    models = {
      # One engine over both cards, whose single prefix cache serves every
      # turn of a session.
      "qwen3.8-27b" = {
        model = "nvidia/Qwen3.8-27B-NVFP4";
        gpus = [
          "ws0"
          "ws1"
        ];
        inherit watermark;
        # Tuning `fp8_gemm` aborts the start, as FlashInfer compares opaque cuBLASLt
        # bytes across ranks. Drop once vLLM pins a release with the fix (after 0.7.8).
        # The list replaces vLLM's default, which skips only the MLA op.
        # https://github.com/flashinfer-ai/flashinfer/issues/10337
        environment.VLLM_FLASHINFER_AUTOTUNE_SKIP_OPS = "trtllm_batch_decode_mla,fp8_gemm";
        # https://unsloth.ai/docs/models/qwen3.8
        # https://recipes.vllm.ai/Qwen/Qwen3.8-27B
        settings = {
          tensor-parallel-size = 2;
          # The native window, pinned so clients compact ahead of it, since
          # vLLM caps the output at the room left rather than refusing.
          max-model-len = 256 * 1024;
          attention-backend = "flashinfer";
          # A card holds more FP8 KV cache than its compute can serve, so
          # NVFP4 would only cost accuracy.
          kv-cache-dtype = "fp8";
          # GiB of pinned host memory over both cards, held in /dev/shm, whose
          # default of half the RAM (125 GiB) needs headroom for the workers.
          kv-offloading-size = 96;
          max-num-seqs = 256;
          max-num-batched-tokens = 16384;
          # Caps the chunk of a long prompt at a fair share of the batch, so
          # short requests are not stuck behind an agent's long context.
          long-prefill-token-threshold = 4096;
          long-prefill-token-threshold-adaptive = true;
          # Admits queued requests whose prefix is cached first, before
          # others evict it.
          cache-aware-admission-window = 16;
          reasoning-parser = "qwen3";
          enable-auto-tool-choice = true;
          tool-call-parser = "qwen3_xml";
          # The watermark requires probabilistic drafting. Three tokens, the
          # recipe's default, suit the few concurrent sessions this engine
          # serves, whose decoding is bound by weight loading.
          speculative-config = {
            method = "mtp";
            num_speculative_tokens = 3;
            draft_sample_method = "probabilistic";
          };
          override-generation-config = {
            min_p = 0.0;
            presence_penalty = 0.0;
            repetition_penalty = 1.0;
            temperature = 1.0;
            top_k = 20;
            top_p = 0.95;
          };
          # A token covers 32x32 pixels, or two frames of them, so each image
          # and video fits `max-num-batched-tokens`. Media arrive as data URLs,
          # since the server has no network.
          limit-mm-per-prompt = {
            image = {
              count = 16;
              width = imgSize;
              height = imgSize;
            };
            video = {
              count = 1;
              num_frames = videoFrames;
              width = videoSize;
              height = videoSize;
            };
            audio.count = 0;
          };
          media-io-kwargs.video.num_frames = videoFrames;
          mm-processor-kwargs = {
            images_kwargs.size = {
              longest_edge = imgSize * imgSize;
              shortest_edge = 4096;
            };
            # The pixels of two frames, which the encoder merges into one.
            videos_kwargs.size = {
              longest_edge = 2 * videoSize * videoSize;
              shortest_edge = 4096;
            };
          };
          # Each card encodes its share of the images with the whole vision
          # tower, rather than all of them with half of it.
          mm-encoder-tp-mode = "data";
          # GiB of preprocessed media, which a conversation resends every
          # turn, mirrored in the API server and the engine.
          mm-processor-cache-gb = 8;
        };
      };

      # https://github.com/QwenLM/Qwen3-Embedding
      "qwen3-embedding-0.6b" = {
        model = "Qwen/Qwen3-Embedding-0.6B";
        gpus = [ "maxq" ];
        settings = pooling // {
          convert = "embed";
          # Weights of 1.2 GB leave KV cache for about four prompts at
          # `max-model-len`, more than a step batches, so compute bounds it.
          gpu-memory-utilization = 0.1;
          # Half the trained 32K, with headroom over the 8K chunks that
          # OpenAI-style clients send, counted with other tokenizers.
          max-model-len = "16K";
          # Trained with MRL, so requests may truncate with `dimensions`.
          hf-overrides.is_matryoshka = true;
        };
      };

      # Scores the documents of a query on `/v1/rerank`, as a classifier over
      # the logits of "no" and "yes", with the instruction a request may set.
      # https://github.com/QwenLM/Qwen3-Embedding
      # https://docs.vllm.ai/en/latest/models/pooling_models/scoring/
      "qwen3-reranker-0.6b" = {
        model = "Qwen/Qwen3-Reranker-0.6B";
        gpus = [ "maxq" ];
        settings = pooling // {
          hf-overrides = {
            architectures = [ "Qwen3ForSequenceClassification" ];
            classifier_from_token = [
              "no"
              "yes"
            ];
            is_original_qwen3_reranker = true;
          };
          chat-template = pkgs.fetchurl {
            url = "https://raw.githubusercontent.com/vllm-project/vllm/v0.36.0/examples/pooling/score/template/qwen3_reranker.jinja";
            hash = "sha256-4e6Y5pqrey2jZu3xxQ787zfjS0oMUPuBYzYhPmjZBHo=";
          };
          # Weights and the activations of a batch of query and chunk pairs.
          gpu-memory-utilization = 0.1;
          max-model-len = "8K";
        };
      };

      # Server-side defaults let any client send a bare chat completion of
      # one page image, optionally with the text `grounding` for layout
      # boxes. Docling's `lightonocr3_4b` preset needs its `model` param set
      # to this name, which LightOn's client reads from the server.
      # https://github.com/lightonai/LightOnOCR
      "lightonocr-3-4b" = {
        model = "lightonai/LightOnOCR-3-4B";
        gpus = [ "maxq" ];
        # Full precision, as upstream tests it, since a transcription needs
        # every character.
        settings = {
          # Weights of 9 GB and the KV cache and linear-attention state of
          # the pages in flight below, about 13 GB at `max-model-len`.
          gpu-memory-utilization = 0.25;
          max-model-len = "18K"; # upstream recommends 18000
          # Pages whose KV cache fits at once, while further ones of LightOn's
          # client, which keeps 64 in flight, queue rather than preempt.
          max-num-seqs = 20;
          # Every page is new, so caching would only cost memory.
          enable-prefix-caching = false;
          mm-processor-cache-gb = 0;
          limit-mm-per-prompt = {
            image = {
              count = 1;
              width = 2048;
              height = 2048;
            };
            video.count = 0;
          };
          default-chat-template-kwargs.enable_thinking = false;
          # Upstream advises against greedy decoding.
          override-generation-config.temperature = 0.1;
        };
      };

      # Auxiliary model for many concurrent short tasks such as captioning,
      # summarizing and suggesting follow-up questions, tuned for throughput
      # rather than the latency of a single request.
      # https://huggingface.co/Qwen/Qwen3.6-35B-A3B
      "qwen3.6-35b-a3b" = {
        model = "nvidia/Qwen3.6-35B-A3B-NVFP4";
        gpus = [ "maxq" ];
        settings = {
          gpu-memory-utilization = 0.5;
          attention-backend = "flashinfer";
          kv-cache-dtype = "fp8";
          # Only a quarter of the layers keep a KV cache, so long documents
          # cost little, while the FP32 linear-attention state of every
          # sequence bounds how many run at once.
          max-model-len = "64K";
          max-num-seqs = 192;
          max-num-batched-tokens = 16384;
          long-prefill-token-threshold = 4096;
          long-prefill-token-threshold-adaptive = true;
          # Requests may still opt into thinking, which the parser separates.
          reasoning-parser = "qwen3";
          default-chat-template-kwargs.enable_thinking = false;
          enable-auto-tool-choice = true;
          tool-call-parser = "qwen3_xml";
          # No MTP, since each draft holds another linear-attention state per
          # sequence, which would halve how many run at once.
          # Upstream's sampling for non-thinking general tasks.
          override-generation-config = {
            min_p = 0.0;
            presence_penalty = 1.5;
            repetition_penalty = 1.0;
            temperature = 0.7;
            top_k = 20;
            top_p = 0.8;
          };
          # A token covers 32x32 pixels, so each image fits `max-num-batched-tokens`.
          limit-mm-per-prompt = {
            image = {
              count = 4;
              width = auxImgSize;
              height = auxImgSize;
            };
            video.count = 0;
            audio.count = 0;
          };
          mm-processor-kwargs.images_kwargs.size = {
            longest_edge = auxImgSize * auxImgSize;
            shortest_edge = 4096;
          };
          # Every image is new, so caching would only cost memory.
          mm-processor-cache-gb = 0;
        };
      };

      # Answers typed questions on `/v1/systemone` with a probability for every
      # option, one forward pass per question. vLLM detects the checkpoint's
      # `decision_config.json`, and since the full attention layers read the
      # prompt in both directions, it turns off chunked prefill and prefix caching.
      # https://docs.vllm.ai/en/latest/models/structured_decisions_models/#decision-30
      "d3" = {
        # Off in favor of the reranker, whose share, with the gains of the
        # auxiliary and OCR models, it needs back.
        enable = false;
        model = "vllm-sr/d3-NVFP4";
        gpus = [ "maxq" ];
        settings = {
          # Weights take 17.2 GB, the rest holds the activations of one prompt
          # at `max-model-len`, which is prefilled in a single step.
          gpu-memory-utilization = 0.25;
          max-model-len = "16K";
        };
      };
    };

    detectors.watermark.profiles = {
      "qwen3.8-27b" = {
        inherit tokenizer;
        inherit watermark;
      };
      # Text marked before MTP was enabled.
      "qwen3.8-27b-gumbel" = {
        inherit tokenizer;
        watermark.settings = {
          algorithm = "gumbel";
          deduplicate_contexts = "all";
        };
      };
    };
  };

  # The models of the Max-Q run their kernels side by side through MPS rather
  # than taking turns, see `options/mps.nix`. Off until tried on the host.
  custom.mps = {
    enable = false;
    devices = [ gpus.maxq ];
    settings.servers.maxq = {
      inherit (config.services.llmhop.vllm) uid;
      allowed_devices = gpus.maxq;
    };
    units = lib.mapAttrs' (_: model: lib.nameValuePair model.unit "maxq") (
      lib.filterAttrs (
        _: model: model.enable && model.gpus == [ "maxq" ]
      ) config.services.llmhop.vllm.models
    );
  };
}
