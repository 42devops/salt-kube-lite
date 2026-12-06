packages:
  pkgs:
    wanted:
      - less
      - openssl
      - conntrack-tools
      - ipvsadm
      - ipset
      - socat
      - kmod
      - iptables-nft
      - iproute
      - ca-certificates
      - binutils
      - unzip
      - bzip2
    required:
      pkgs:
        - kmod
        - socat
        - conntrack-tools
        - ipset
        - ipvsadm
