# Production overrides template (replace VIP, internal mirror, NTP, and S3 bucket before deployment)
kubernetes:
  lookup:
    version: v1.32.3
    local_install: True
    package_url: "https://artifacts.internal.example.com/kubernetes"
    kube-apiserver:
      services_cidr: '10.96.0.0/16'
      cluster_ip: '10.96.0.1'
      encryption_provider: 'aesgcm'
      # Inject via Vault / Salt SDB / GPG pillar in production; leave empty for CA-generated key
      encryption_key: ''
      encryption_keys: []
      apiserver_port: '6443'
      lb:
        mode: 'external'
        bind_address: '127.0.0.1'
        port: 16443
      PUBLIC_ADDRESS: '10.0.10.10'
      external_fqdn: 'k8s-api.prod.internal'
      service_account_issuer: 'https://k8s-api.prod.internal:6443'
    kube-controller-manager:
      bind_address: '127.0.0.1'
      cluster_cidr: '10.200.0.0/16'
    kube-scheduler:
      bind_address: '127.0.0.1'
    kube-proxy:
      mode: 'ipvs'
      ipvs:
        strict_arp: True
        scheduler: 'rr'
    kubelet:
      port: '10250'
      max_pods: 110
      compute-resources:
        kube:
          cpu: '200m'
          memory: '512Mi'
          ephemeral-storage: '2Gi'
        system:
          cpu: '200m'
          memory: '512Mi'
          ephemeral-storage: '2Gi'
      eviction-hard:
        memory.available: '500Mi'
        nodefs.available: '15%'
        nodefs.inodesFree: '10%'
        imagefs.available: '15%'
        pid.available: '10%'
      pod_pids_limit: 4096
      dns:
        cluster_ip: '10.96.0.10'
        domain: 'cluster.local'
        replicas: '3'
    runtime_configs: []

cni:
  plugin: 'cilium'
  cilium:
    version: '1.16.5'
    cli_version: 'v0.16.22'
    kube_proxy_replacement: True
    hubble_enabled: True
