kubernetes:
  lookup:
    version: v1.32.3
    local_install: True
    package_url: "https://dl.k8s.io"
    kubectl:
      hashes:
        amd64: ab209d0c5134b61486a0486585604a616a5bb2fc07df46d304b3c95817b2d79f
        arm64: 6c2c91e760efbf3fa111a5f0b99ba8975fb1c58bb3974eca88b6134bcf3717e2
    kube-apiserver:
      hashes:
        amd64: 33c89dc68ab4a1949970294dd851fe6afec04f65931d01f9b280d16daab1d7d3
        arm64: 917263f987ce1261547708aa5c8e4e96308ed14f39beac1f1d27c93cbae50e29
      services_cidr: '10.96.0.0/16'
      cluster_ip: '10.96.0.1'
      # Leave encryption_key/encryption_keys empty to auto-generate a unique
      # 32-byte key on roles:ca (distributed only to roles:kube-master via Mine ACL),
      # or inject keys from Vault/SDB/encrypted pillar for external key management.
      encryption_provider: 'aesgcm'
      encryption_key: ''
      encryption_keys: []
      apiserver_port: '6443'
      # API Server HA load-balancer settings:
      #   mode: 'local'    -> per-worker HAProxy L4 TCP proxy with active health checks to all roles:kube-master
      #   mode: 'external' -> workers connect directly to PUBLIC_ADDRESS (VIP / cloud LB)
      lb:
        mode: 'local'
        bind_address: '127.0.0.1'
        port: 16443
        check_interval: '3s'
        check_fall: 2
        check_rise: 2
      PUBLIC_ADDRESS: '172.16.10.10'
      external_fqdn: 'server.kubernetes.local'
      service_account_issuer: 'https://server.kubernetes.local:6443'
    kube-controller-manager:
      hashes:
        amd64: c1a61d8848660852968f96ced6dec12bc46e9c4be3bf5b9ecaf1f48635178c82
        arm64: e2e809a0c59a8f40debae5af3b0fb0995ea05e3de0e2706644fec7a082672ce2
      bind_address: '127.0.0.1'
      cluster_cidr: '10.200.0.0/16'
    kube-proxy:
      hashes:
        amd64: c9e0149f71971512ab2eb8bf6d3adeb92a6421f28c825603f204f7d5eb4e1910
        arm64: f1a0cb1716b90cfa797dd648a2ab0b85595c6b9ceae754503c6757a8c21cc363
      # Use 'ipvs' on production Linux kernels with ip_vs modules; 'iptables' for minimal/container kernels.
      mode: 'iptables'
      ipvs:
        strict_arp: True
        scheduler: 'rr'
    kube-scheduler:
      hashes:
        amd64: 74bab316b31d0732a7c89408dee6abe2fc7e07e51aa03ef56f44ac4a296122be
        arm64: d8c083cd8710f67568bb19a7fa9aa8c3f9e7d49b1a9be6d2e30a7911035df24a
      bind_address: '127.0.0.1'
    kubelet:
      hashes:
        amd64: 024bb7faffa787c7717a2b37398a8c6df35694a8585a73074b052c3f4c4906ce
        arm64: 5c3c98e6e0fa35d209595037e05022597954b8d764482417a9588e15218f0fe2
      port: '10250'
      max_pods: 110
      compute-resources:
        kube:
          cpu: '100m'
          memory: '256Mi'
          ephemeral-storage: '1Gi'
        system:
          cpu: '100m'
          memory: '256Mi'
          ephemeral-storage: '1Gi'
      eviction-hard:
        memory.available: '200Mi'
        nodefs.available: '10%'
        nodefs.inodesFree: '5%'
        imagefs.available: '10%'
        pid.available: '5%'
      pod_pids_limit: 4096
      image_gc_high_threshold_percent: 85
      image_gc_low_threshold_percent: 80
      drain-timeout: '600'
      # DNS service IP (must be inside 'services_cidr')
      dns:
        cluster_ip: '10.96.0.10'
        domain: 'cluster.local'
        replicas: '2'
    feature_gates: ''
    runtime_configs: []
    admission_control:
      - 'NamespaceLifecycle'
      - 'NodeRestriction'
      - 'LimitRanger'
      - 'ServiceAccount'
      - 'DefaultStorageClass'
      - 'ResourceQuota'


paths:
  service_account_key: '/etc/pki/sa.key'
  service_account_crt: '/etc/pki/sa.crt'
  var_kubelet: '/var/lib/kubelet'
  kubeconfig: '/var/lib/kubernetes/admin.kubeconfig'
  kube_scheduler_config: '/var/lib/kubernetes/kube-scheduler.kubeconfig'
  kube_controller_manager_config: '/var/lib/kubernetes/kube-controller-manager.kubeconfig'
  kubelet_config: '/var/lib/kubelet/kubeconfig'
  kube_proxy_config: '/var/lib/kube-proxy/kubeconfig'

# set log level for kubernetes services
kube_log_level: '2'

# CNI network configuration ('bridge' for minimal/KTHW, 'cilium' for production NetworkPolicy/eBPF)
cni:
  plugin: 'bridge'
  cni_plugins_version: 'v1.6.2'
  cni_plugins_hashes:
    amd64: 'b8e811578fb66023f90d2e238d80cec3bdfca4b44049af74c374d4fae0f9c090'
    arm64: '01e0e22acc7f7004e4588c1fe1871cc86d7ab562cd858e1761c4641d89ebfaa4'
  # Per-node Pod CIDR mapping for bridge CNI + static routes
  pod_cidrs:
    minion01: '10.200.0.0/24'
    minion02: '10.200.1.0/24'
    minion03: '10.200.2.0/24'
  # Modern Cilium GA settings (used when cni:plugin == 'cilium')
  cilium:
    version: '1.16.5'
    cli_version: 'v0.16.22'
    kube_proxy_replacement: False
    hubble_enabled: False

addons:
  dns: True
  coredns_version: 'v1.11.3'
