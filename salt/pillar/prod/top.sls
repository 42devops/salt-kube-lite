prod:
  '*':
    - common
    - salt.salt
    - salt.mine
    - salt.minion
    - kube.params
    - kube.ca-cert
    - containerd
  'roles:salt':
    - match: grain
    - salt.master
  'roles:ca':
    - match: grain
    - kube.ca
  'roles:etcd':
    - match: grain
    - etcd
  'os:Ubuntu':
    - match: grain
    - common.packages_ubuntu
  'os_family:RedHat':
    - match: grain
    - common.packages_centos
