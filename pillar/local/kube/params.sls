kubernetes:
  lookup:
    version: v1.18.6
    local_install: True
    package_url: "https://storage.googleapis.com/kubernetes-release/release"
    kube-apiserver:
      hash: 324f8ef893a38da784c6d9f178ba1074ba2ad6b2d56ab50675d522b547d5a550
      services_cidr: '10.24.0.0/16'
      cluster_ip: '10.24.0.1'
      encryption_key: q7wCru4rcMib0pQl5RX6QavKFZNMGNTfk6jNZwWC5es=
      apiserver_port: '6443'
      PUBLIC_ADDRESS: '172.16.10.10'
      external_fqdn: ''
    kube-controller-manager:
      hash: 32e44d4b61f3e64cd3f30b8960a609e67d361b20a65f8564a1e1cd7a71109620
      cluster_cidr: '10.200.0.0/16'
    kube-proxy:
      hash: 4974177fc21b6d88272b44d939970ea0de3fc2ce97ee761cc3a156f344c3dfca
    kube-scheduler:
      hash: 7f21da6b92a139be44ec73d93bdf7d025b51ada3f3eb2433404dc3e4c7acd915
    kubelet:
      hash: 2eb9baf5a65a7b94c653dbd7af03a768a520961eb27ef369e43ef12711e22d4a
      port: '10250'
      # infra container to use instead of downloading gcr.io/google_containers/pause
      # pod_infra_container_image: 172.21.3.76:5000/k8s/pause-amd64:3.1
      compute-resources:
        kube:
          cpu: ''
          memory: ''
          ephemeral-storage: ''
          # example:
          # cpu: 100m
          # memory: 100M
          # ephemeral-storage: 1G
        system:
          cpu: ''
          memory: ''
          ephemeral-storage: ''
      eviction-hard: ''
      # example:
      # eviction-hard: memory.available<500M
      # Drain timeout, in seconds
      drain-timeout: '600'
      # DNS service IP and some other stuff (must be inside the 'services_cidr')
      dns:
        cluster_ip:     '10.24.0.2'
        domain:         'cluster.local'
        replicas:       '3'
    # kubernetes feature gates to be enabled
    # https://kubernetes.io/docs/reference/feature-gates/
    # params passed to the --feature-gates cli flag.
    feature_gates: ''
    #runtime configurations that may be passed to apiserver.
    # can be used to turn on/off specific api versions.
    # api/all is special key to control all api versions
    runtime_configs:
      - admissionregistration.k8s.io/v1alpha1
      - batch/v2alpha1
    admission_control:
      # - 'Initializers'
      - 'NamespaceLifecycle'
      - 'LimitRanger'
      - 'ServiceAccount'
      - 'NodeRestriction'
      - 'PersistentVolumeLabel'
      - 'DefaultStorageClass'
      - 'ResourceQuota'
      - 'DefaultTolerationSeconds'

# the cluster domain name used for internal infrastructure host <-> host  communication
internal_infra_domain: 'infra.devops.local'
ldap_internal_infra_domain: 'dc=infra,dc=devops,dc=local'
paths:
  service_account_key: '/etc/pki/sa.key'
  var_kubelet:    '/var/lib/kubelet'
  kubeconfig:     '/var/lib/kubernetes/kubeconfig'
  kube_scheduler_config: '/var/lib/kubernetes/kube-scheduler.kubeconfig'
  kube_controller_manager_config: '/var/lib/kubernetes/kube-controller-manager.kubeconfig'
  kubelet_config: '/var/lib/kubernetes/kubelet-config'
  kube_proxy_config: '/var/lib/kubernetes/kube-proxy-config'

# set log level for kubernetes services
# 0 - Generally useful for this to ALWAYS be visible to an operator.
# 1 - A reasonable default log level if you don't want verbosity.
# 2 - Useful steady state information about the service and important log
#     messages that may correlate to significant changes in the system.
#     This is the recommended default log level for most systems.
# 3 - Extended information about changes.
# 4 - Debug level verbosity.
# 6 - Display requested resources.
# 7 - Display HTTP request headers.
# 8 - Display HTTP request contents.
kube_log_level:   '2'

# CNI network configuration
cni:
  plugin: 'cilium'
  cilium_version: 'v1.9.5'
  cni_plugins_version: 'v0.8.6'
  cni_plugins_hash: '994fbfcdbb2eedcfa87e48d8edb9bb365f4e2747a7e47658482556c12fd9b2f5'


