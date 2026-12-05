sysctl:
  lookup:
    pkg: procps
    config:
      location: '/etc/sysctl.d'
  params:
    fs.file-max:
      value: 100000
      config: fs.conf
    vm.swappiness:
      value: 0
      config: kubernetes.conf
    net.ipv4.ip_forward:
      value: 1
      config: kubernetes.conf
chrony:
  ntpservers:
    - '0.pool.ntp.org'
    - '1.pool.ntp.org'
    - '2.pool.ntp.org'
    - '3.pool.ntp.org'
hw:
  # the default private network interface
  netiface: 'eth1'

# the cluster domain name used for internal infrastructure host <-> host communication
internal_infra_domain: 'kubernetes.local'
