# The models and the watermark detector are served by pythia's llmhop, which
# authenticates Hivegent with the key of its client `hivegent`, the
# credential `hivegent.LLM__PROVIDERS__PYTHIA__API_KEY`, see README.
{
  lib,
  config,
  inputs,
  ...
}:
let
  pythia = inputs.self.nixosConfigurations.pythia.config;
  inherit (pythia.services.llmhop.vllm) models detectors;
  chatModel = "qwen3.8-27b";
  auxModel = "qwen3.6-35b-a3b";
  ocrModel = "lightonocr-3-4b";
  # The task of the embedding queries and the reranker.
  retrievalTask = "Given a question, retrieve passages that answer it";
  # The model's own limit, since it rejects a request over it.
  maxImages = model: models.${model}.settings.limit-mm-per-prompt.image.count;
  withTransparency = lib.mkIf (detectors ? watermark);
in
{
  services.hivegent.settings = {
    # Scanned PDFs and images go to pythia's GPU, page by page, in place of
    # Tesseract.
    conversion.ocr.model = {
      endpoint = "pythia";
      model = ocrModel;
      preset = "lightonocr3_4b";
      # The pages the model serves at once, for each document, since vLLM
      # queues the rest rather than preempting.
      concurrency = models.${ocrModel}.settings.max-num-seqs;
    };

    llm = {
      default = chatModel;
      aux = auxModel;
      # The images of a document described at once, which the auxiliary
      # model batches rather than any rate limit refusing them.
      caption_concurrency = 16;
      providers.pythia = {
        base_url = "${pythia.services.caddy.virtualHosts.root.url}/v1";
        inference_provider = "vllm";
      };
      models = {
        ${chatModel} = {
          provider = "pythia";
          model = chatModel;
          vision = true;
          max_images = maxImages chatModel;
          # Qwen3.8 implements `xhigh` in place of `high`.
          reasoning_overrides.high = "xhigh";
        };
        # Only fills the aux role, with reasoning off.
        ${auxModel} = {
          provider = "pythia";
          model = auxModel;
          vision = true;
          max_images = maxImages auxModel;
          chat = false;
        };
      };
    };

    # A change of model or dimension re-embeds every chunk at boot.
    embedding = {
      # Use the OpenAI-compatible embeddings API served by pythia's vLLM.
      provider = "openai";
      endpoint = "pythia";
      model = "qwen3-embedding-0.6b";
      # The model's native size.
      dimension = 1024;
      # Qwen3-Embedding instructs queries, while documents take no prefix.
      query_prefix = "Instruct: ${retrievalTask}\nQuery:";
      # Requests in flight per document or page of a re-embedding, queued by vLLM.
      concurrency = 16;
      # vLLM truncates over-long chunks rather than refusing them.
      request.extra_body.truncate_prompt_tokens = -1;
    };

    # Rescores the hybrid candidates of every search on pythia.
    rerank = {
      provider = "http";
      endpoint = "pythia";
      model = "qwen3-reranker-0.6b";
      instruction = retrievalTask;
      # vLLM truncates a chunk over `max-model-len` rather than failing the search.
      request.truncate_prompt_tokens = -1;
    };

    transparency = withTransparency {
      endpoint = "pythia";
      detector_path = "/llmhop/proxy/${detectors.watermark.name}/detect";
      report_issuer = config.services.caddy.virtualHosts.hivegent.url;
      contact_email = config.custom.admin.mail;
    };
  };

  custom.credstore = withTransparency {
    "hivegent.TRANSPARENCY__SECRET_KEY" = "od -An -N32 -tx1 /dev/urandom | tr -d ' \\n'";
  };
}
