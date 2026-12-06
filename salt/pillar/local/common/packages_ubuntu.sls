packages:
  pkgs:
    wanted:
      - less
      - curl
      - openssl
      - conntrack
      - socat
      - ipset
      - kmod
      - iptables
      - iproute2
      - ca-certificates
      - unzip
      - bzip2
    required:
      pkgs:
        - curl
        - kmod
        - socat
        - conntrack
        - ipset
        - ipvsadm
