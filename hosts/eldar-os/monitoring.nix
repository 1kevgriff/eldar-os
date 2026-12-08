# Telemetry for this machine and Eldar's VM, to size and tune them from data:
#   - atop in both, logging every process each minute to /var/log/atop
#     (`atop -r /var/log/atop/atop_YYYYMMDD`, then `t`/`T` to step through time);
#   - node_exporter (whole-system) and process-exporter (CPU and memory per
#     process name) in both, scraped by Prometheus here;
#   - Grafana here, on its own tailnet node, with those dashboards provisioned.
# Everything listens on loopback or the VM link only; the tailnet proxy is the
# one way in, and it lets only the allowed tailnet user through.
{ config, lib, pkgs, ... }:
let
  vmAddr = config.eldar-os.eldarVm.address;
  # Off the common defaults (9100, 9256): the VM's dev stacks bind what they like.
  nodePort = 19100;
  processPort = 19256;
  grafanaPort = 3001;

  atop = {
    programs.atop.enable = true;
    # The default is every 10 minutes, too coarse to catch a build.
    systemd.services.atop.environment = { LOGINTERVAL = "60"; LOGGENERATIONS = "14"; };
  };
  exporters = listenAddress: {
    services.prometheus.exporters.node = {
      enable = true;
      inherit listenAddress;
      port = nodePort;
    };
    services.prometheus.exporters.process = {
      enable = true;
      inherit listenAddress;
      port = processPort;
      # One group per executable name (node, dotnet, VBCSCompiler, claude, ...).
      settings.process_names = [{ name = "{{.Comm}}"; cmdline = [ ".+" ]; }];
    };
  };

  # CPU and memory per process name, for the instance picked at the top.
  processDashboard = pkgs.writeText "processes.json" (builtins.toJSON {
    uid = "eldar-processes";
    title = "Processes";
    schemaVersion = 39;
    refresh = "30s";
    time = { from = "now-6h"; to = "now"; };
    templating.list = [{
      name = "instance";
      type = "query";
      datasource = { type = "prometheus"; uid = "prometheus"; };
      query = "label_values(namedprocess_namegroup_num_procs, instance)";
      refresh = 2;
    }];
    panels = lib.imap0 (i: p: {
      id = i + 1;
      type = "timeseries";
      title = p.title;
      gridPos = { x = 0; y = i * 12; w = 24; h = 12; };
      datasource = { type = "prometheus"; uid = "prometheus"; };
      fieldConfig.defaults = { unit = p.unit; custom = { stacking.mode = "normal"; fillOpacity = 30; }; };
      options.legend = { displayMode = "table"; placement = "right"; calcs = [ "mean" "max" ]; sortBy = "Max"; sortDesc = true; };
      targets = [{ refId = "A"; expr = p.expr; legendFormat = "{{groupname}}"; }];
    }) [
      { title = "CPU (cores)"; unit = "none";
        expr = ''topk(12, sum by (groupname) (rate(namedprocess_namegroup_cpu_seconds_total{instance="$instance"}[2m])))''; }
      { title = "Resident memory"; unit = "bytes";
        expr = ''topk(12, namedprocess_namegroup_memory_bytes{instance="$instance", memtype="resident"})''; }
    ];
  });
  # The community "Node Exporter Full" dashboard (grafana.com/dashboards/1860).
  nodeDashboard = pkgs.fetchurl {
    url = "https://grafana.com/api/dashboards/1860/revisions/46/download";
    name = "node-exporter-full.json";
    hash = "sha256-5Y3cXcU11MkB+U2pZIvD49Wue2946Y4YW86LKJlhzqM=";
  };
in
{
  imports = [ atop (exporters "127.0.0.1") ];
  config = {
    eldar-os.eldarVm.config.imports = [ atop (exporters vmAddr) ];

    services.prometheus = {
      enable = true;
      listenAddress = "127.0.0.1";
      retentionTime = "90d";
      globalConfig.scrape_interval = "15s";
      scrapeConfigs = [
        {
          job_name = "node";
          static_configs = [
            { targets = [ "127.0.0.1:${toString nodePort}" ]; labels.instance = "eldar-os"; }
            { targets = [ "${vmAddr}:${toString nodePort}" ]; labels.instance = "eldar"; }
          ];
        }
        {
          job_name = "process";
          static_configs = [
            { targets = [ "127.0.0.1:${toString processPort}" ]; labels.instance = "eldar-os"; }
            { targets = [ "${vmAddr}:${toString processPort}" ]; labels.instance = "eldar"; }
          ];
        }
      ];
    };

    services.grafana = {
      enable = true;
      settings = {
        server = { http_addr = "127.0.0.1"; http_port = grafanaPort; };
        # The tailnet proxy already admits only Kevin, so no second login.
        "auth.anonymous" = { enabled = true; org_role = "Admin"; };
        auth.disable_login_form = true;
        analytics = { reporting_enabled = false; check_for_updates = false; check_for_plugin_updates = false; };
        # Signs stored data source secrets; there are none (all provisioned,
        # unauthenticated), so a lost key costs nothing. Made on first start.
        security.secret_key = "$__file{/var/lib/grafana/secret_key}";
      };
      provision = {
        datasources.settings.datasources = [{
          name = "Prometheus";
          uid = "prometheus";
          type = "prometheus";
          url = "http://127.0.0.1:${toString config.services.prometheus.port}";
          isDefault = true;
        }];
        dashboards.settings.providers = [{
          name = "eldar-os";
          options.path = pkgs.linkFarm "grafana-dashboards" [
            { name = "processes.json"; path = processDashboard; }
            { name = "node-exporter-full.json"; path = nodeDashboard; }
          ];
        }];
      };
    };
    systemd.services.grafana.preStart = lib.mkBefore ''
      [ -s /var/lib/grafana/secret_key ] || (umask 077; ${pkgs.openssl}/bin/openssl rand -hex 32 > /var/lib/grafana/secret_key)
    '';

    eldar-os.tailnetProxies.grafana = {
      hostname = "eldar-grafana";
      target = "http://127.0.0.1:${toString grafanaPort}";
      environmentFile = config.sops.secrets.supervisor-web-env.path;
    };
  };
}
