# Hivegent on raise, with what it reaches and who reaches it in `network.nix`,
# its models on pythia in `models.nix`, and its sign-in in `auth.nix`.
{ lib', config, ... }:
let
  workerProcesses = 8;
in
{
  imports = lib'.flocken.getModules ./.;

  services.hivegent = {
    enable = true;

    postgresql.createLocally = true;

    # Docling's layout and table models run on the dedicated RTX PRO 4500,
    # unless the driver is off, as in the VM.
    cuda = config.custom.enableNvidia;

    # The token left in the credential store by the host's former vLLM, so the
    # hub serves the downloads of `hivegent-fetch` at authenticated rate limits.
    hfToken = "${config.custom.credstoreDirectory}/huggingface.token";

    settings = {
      # 32-core, 128 GB host shared with Postgres, Rauthy, and RAGold.
      compute = {
        # Each worker converts one document at a time and holds its own models
        # on the GPU, so 8 share its 32 GB.
        worker_processes = workerProcesses;
        # Total budget split across the workers (3 each) for parsing and
        # rendering pages, while the rest stays with Postgres and the other
        # services.
        num_threads = 24;
      };

      # Twice the workers, so the pool stays busy while documents wait on
      # pythia's models for their pages and images.
      jobs.max_concurrency = 2 * workerProcesses;

      # Short-lived pdfium paging processes, light next to the pool.
      isolation.max_workers = 4;

      # The corpus is German-only; each extra OCR language widens
      # Tesseract's beam search (~25% slower with deu+eng).
      conversion.ocr.languages = [ "deu" ];
    };
  };
}
