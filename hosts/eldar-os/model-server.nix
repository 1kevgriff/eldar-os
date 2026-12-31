# Eldar's way to one Ollama server elsewhere on the tailnet (a desktop with
# the memory for large local models). The VM can't reach the tailnet, and that
# stays: it calls http://<hostAddress>:11434 here, on the VM link only, and
# the host passes the request on over its own tailnet connection.
#
# Ollama has no login, and its API also deletes, downloads and overwrites
# models. So only the paths below get through: chat, generate and list.
#
# The server's address is private: the secrets repo's supervisor/model-server.conf
# holds nginx's `server <tailnet IP>:11434;` line (an IP, so nginx starts
# without waiting for tailnet DNS). Restart nginx after changing it. The tailnet
# policy must let the host's tag reach that port (docs/install.md).
{ config, lib, ... }:
let
  vm = config.eldar-os.eldarVm;
  port = 11434; # Ollama's own, so clients need only a different host
  upstream = "/var/lib/eldar-os/secrets/supervisor/model-server.conf";
  paths = [
    "/api/chat"
    "/api/generate"
    "/api/tags"
    # the same, for OpenAI-style clients
    "/v1/chat/completions"
    "/v1/models"
  ];
in
{
  eldar-os.eldarVm.hostPorts = [ port ];

  services.nginx = {
    enable = true;
    upstreams.model-server.extraConfig = "include ${upstream};";
    virtualHosts.model-server = {
      listen = [{ addr = vm.hostAddress; inherit port; }];
      # Exact matches, each sent on as written here rather than as the client
      # spelled it, so no encoding of a path reaches anything else.
      locations = lib.genAttrs' paths (p: lib.nameValuePair "= ${p}" {
        proxyPass = "http://model-server${p}";
      }) // {
        "/".return = "403";
      };
      extraConfig = ''
        client_max_body_size 64m; # images, long contexts
        proxy_http_version 1.1;
        proxy_buffering off; # answers stream token by token
        proxy_connect_timeout 10s;
        # Requests queue behind each other there, and loading a model is slow.
        proxy_read_timeout 1h;
      '';
    };
  };
  systemd.services.nginx = {
    # A machine without the secrets repo (a dry run, a fork) has no server to use.
    unitConfig.ConditionPathExists = upstream;
    # The VM link has its address only once the VM is up: keep trying.
    startLimitIntervalSec = lib.mkForce 0;
  };
}
