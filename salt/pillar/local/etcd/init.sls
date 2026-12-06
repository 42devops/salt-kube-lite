etcd:
  pkg: 'etcd'
  version: 'v3.5.36'
  hashes:
    amd64: '2733753e388c044b178290dd35fb1263f919254b882f602425848b8c13b54e6d'
    arm64: 'f1b93e5089b3f4b3e6d40b8377475e8ee675bbcc971de553daa9a79143441993'
  data_dir: '/var/lib/etcd'
  initial-cluster-token: 'k8s-etcd-cluster'
  local_install: true
  log_level: 'warn'
  # Production MVCC compaction, 8 GiB backend quota, metrics, and staggered defrag
  auto_compaction_mode: 'periodic'
  auto_compaction_retention: '1'
  quota_backend_bytes: 8589934592
  snapshot_count: 10000
  election_timeout: 1000
  heartbeat_interval: 100
  listen_metrics_urls: 'http://127.0.0.1:2381'
  defrag_schedule: 'Sun *-*-* 03:00:00'
  defrag_randomized_delay: '30m'
  backup_dir: '/var/backups/etcd'
  backup_schedule: '*-*-* 02:00:00'
  backup_randomized_delay: '10m'
  backup_retention_days: 7
  backup_s3_uri: ''
