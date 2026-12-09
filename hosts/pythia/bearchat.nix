# Chat interface at `/chat`, on the same origin as llmhop, whose tokens sign
# users in, see README.
{ inputs, config, ... }:
{
  imports = [ inputs.bearchat.nixosModules.default ];

  # Browsers stall over HTTP/3 through OpenVPN, and the protocols apply to
  # the whole listener, so llmhop on the same vhost loses HTTP/3 too.
  custom.serversExtraConfig = "protocols h1 h2";

  services.bearchat = {
    enable = true;
    virtualHost = "root";
    # The root path would shadow llmhop's routes under `/v1` and `/llmhop`.
    path = "/chat";
    redirectRoot = true;
    upstream = "unix/${config.services.llmhop.gateway.listen.default.socket}";
    settings = {
      locked.model = "qwen3.8-27b";
      # The chat template rejects the other levels.
      reasoningLevels."qwen3.8-27b" = [
        "provider-default"
        "low"
        "medium"
        "xhigh"
      ];
    };
  };
}
