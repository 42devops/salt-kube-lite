{% from '_macros/kubectl.jinja' import orch_state, orch_fn with context %}
{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set cni = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) -%}
{%- set lb = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- set worker_sls = ['swap.disable'] + (['kube-apiserver-lb'] if lb == 'local' else []) + ['kube-cni', 'containerd', 'kubelet'] + ([] if (cni == 'cilium' and kpr) else ['kube-proxy']) -%}
{%- set addon_sls = ['kube-addons'] + (['kube-cni.cilium'] if cni == 'cilium' else []) -%}

{{ orch_fn('set-bootstrap-in-progress-flag', 'roles:(ca|salt|kube-master|kube-minion|etcd)', 'grains.setval', env, tgt_type='grain_pcre', arg=['bootstrap_in_progress', True]) }}
{{ orch_fn('sync-all-nodes', '*', 'saltutil.sync_all', env, kwarg={'refresh': True}, req='set-bootstrap-in-progress-flag') }}
{{ orch_fn('update-mine-initial', '*', 'mine.update', env, req='sync-all-nodes') }}
{{ orch_state('base-setup', '*', ['packages', 'sysctl', 'etc-hosts', 'chrony'], env, req='update-mine-initial') }}
{{ orch_state('ca-setup', 'roles:ca', ['caserver'], env, tgt_type='grain', req='base-setup') }}
{{ orch_fn('update-mine-ca', 'roles:ca', 'mine.update', env, tgt_type='grain', req='ca-setup') }}
{{ orch_state('cert-setup', 'roles:(etcd|kube-master|kube-minion)', ['caserver.ca-cert', 'cert'], env, tgt_type='grain_pcre', req='update-mine-ca') }}
{{ orch_state('etcd-setup', 'roles:etcd', ['etcd'], env, tgt_type='grain', batch=3, timeout=300, req='cert-setup') }}
{{ orch_state('kube-master-setup', 'roles:kube-master', ['kube-apiserver', 'kube-controller-manager', 'kube-scheduler'], env, tgt_type='grain', batch=1, timeout=300, req='etcd-setup') }}
{{ orch_state('kube-minion-setup', 'roles:kube-minion', worker_sls, env, tgt_type='grain', batch=5, timeout=300, req='kube-master-setup') }}
{% if cni == 'bridge' %}
{{ orch_state('pod-routes-setup', 'roles:(kube-master|kube-minion)', ['kube-cni.bridge.routes'], env, tgt_type='grain_pcre', req='kube-minion-setup') }}
{% endif %}
{{ orch_state('services-setup', 'roles:kube-master', addon_sls, env, tgt_type='grain', batch=1, timeout=300, req='pod-routes-setup' if cni == 'bridge' else 'kube-minion-setup') }}
{{ orch_state('super-master-wait-for-services', 'roles:kube-master', ['kube-addons.coredns.deployment-wait'], env, tgt_type='grain', req='services-setup') }}
{{ orch_fn('set-bootstrap-complete-flag', 'bootstrap_in_progress:true', 'grains.setval', env, tgt_type='grain', arg=['bootstrap_complete', True], req='super-master-wait-for-services') }}
{{ orch_fn('clear-bootstrap-in-progress-flag', 'bootstrap_in_progress:true', 'grains.delval', env, tgt_type='grain', arg=['bootstrap_in_progress'], kwarg={'destructive': True}, req='set-bootstrap-complete-flag') }}
{{ orch_state('refresh-motd', 'roles:(ca|salt|kube-master|kube-minion|etcd)', ['motd'], env, tgt_type='grain_pcre', req='clear-bootstrap-in-progress-flag') }}
