{
  lib,
  pkgs,
  config,
  ...
}:
{
  systemd.services.postgresql.serviceConfig.PrivateNetwork = true;

  services.postgresql = {
    enable = true;
    package = pkgs.postgresql_18;
    extensions = ps: [ ps.pgvector ];

    # Every client (Hivegent, Rauthy, the backups) is local, so serve the unix
    # socket only, and let each service role reach just its own database.
    settings = {
      listen_addresses = lib.mkForce "";
      # Sized for the 128 GB host, whose page cache holds most of the rest.
      shared_buffers = "8GB";
      effective_cache_size = "48GB";
      # Holds the HNSW graph of the chunks while it is built after a re-embed,
      # which spills to disk and slows down many times over otherwise.
      maintenance_work_mem = "4GB";
      # Which autovacuum would otherwise take for each of its workers.
      autovacuum_work_mem = "256MB";
      max_parallel_maintenance_workers = 8;
      work_mem = "32MB";
      # SSD storage.
      random_page_cost = 1.1;
      effective_io_concurrency = 200;
      # Compiling costs more than the short queries of the services gain.
      jit = false;
    };
    authentication = lib.mkForce ''
      local all      postgres peer map=postgres
      local sameuser all      peer
    '';
  };

  services.postgresqlBackup = {
    enable = true;
    compression = "zstd";
    databases = config.services.postgresql.ensureDatabases;
    # Each dump recreates its database with owners and grants, whose roles
    # `ensureUsers` provisions, so a restore needs no further steps.
    pgdumpOptions = "--clean --if-exists --create";
  };
}
