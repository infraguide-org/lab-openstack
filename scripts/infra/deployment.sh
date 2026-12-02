#!/usr/bin/env bash
# Source: https://github.com/infraguide-org/lab-openstack
# Copyright (c) 2026 infraguide.org, MIT License

set -e

# include the script from setup-sandbox
curl -sSL --proxy http://proxy.lab.nfgd.net:3128 https://nfgd.net/raw/setup-sandbox/scripts/infra/deployment.sh | bash

##############################################################################
# Routes to the external networks (floating IPs) via the router, it holds the
# first host (.1) of the management network. external_network_conf comes from
# create-vm through /etc/env.json (env: of deployment in server_conf)
MGMT_IF="mgmt0"
NETPLAN_ROUTES="/etc/netplan/80-lab-external-routes.yaml"

python3 - "$MGMT_IF" "$NETPLAN_ROUTES" <<'PY'
import ipaddress, json, os, sys, yaml

mgmt_if, netplan_routes = sys.argv[1:3]
env    = json.load(open("/etc/env.json"))
nets   = env.get("external_network_conf") or {}
own    = (env.get("netconf") or {}).get(mgmt_if, {}).get("ip")
rename = yaml.safe_load(open("/etc/netplan/70-lab-rename-ifaces.yaml"))
# netplan id (eth1, ...) of the renamed management interface
ids    = {v["set-name"]: k for k, v in rename["network"]["ethernets"].items()}

if not nets:
    sys.exit(0)
if not own or mgmt_if not in ids:
    sys.exit(f"{mgmt_if}: no address or not an interface of this VM")

via    = str(next(ipaddress.ip_interface(own).network.hosts()))
# the same networks as router.sh, only those with addr and gateway
routes = [{"to": str(ipaddress.ip_network(net["addr"])), "via": via}
          for net in nets.values() if net.get("addr") and net.get("gateway")]
if not routes:
    sys.exit(0)

network = {"version": 2, "ethernets": {ids[mgmt_if]: {"routes": routes}}}
with open(netplan_routes, "w") as f:
    os.fchmod(f.fileno(), 0o600)
    yaml.safe_dump({"network": network}, f, sort_keys=False)
PY

if [ -f "$NETPLAN_ROUTES" ]; then
  netplan generate
  netplan apply
fi


# no dialogs (debconf, needrestart) and no reading from stdin: the script itself
# comes through the pipe of "curl | bash" and must not be consumed by apt
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

apt-get update

apt-get install -y \
  crudini          \
  make             \
  ovn-common       \
  skopeo           \
  </dev/null

SYS_USER_NAME=deploy

sudo -i -u $SYS_USER_NAME bash << "AS_SYS_USER"
cat >> ~/.profile <<EOF

alias lab-stack='tmuxp load -y ~/lab-openstack/conf/tmuxp.yaml'
EOF

mkdir -p lab-openstack && \
curl -sSL https://github.com/infraguide-org/lab-openstack/archive/HEAD.tar.gz | \
tar -xz -C lab-openstack --strip-components=1

ln -s ~/lab-openstack/deploy/kolla-ansible openstack
ln -s ~/lab-openstack/deploy/cephadm       ceph

cat >> ~/.profile <<"EOF"
##############################################################################
# openstack

export OPENSTACK_DIR=~/openstack

if [ -z "$VIRTUAL_ENV" -a -L ~/venv/openstack ]
then
  source ~/venv/openstack/bin/activate
fi
export ARA_HOME=$VIRTUAL_ENV/lib/python3.12/site-packages/ara


ADMIN_OPENRC_FILE=$OPENSTACK_DIR/custom-config/lab/admin-openrc.sh
if [ -f $ADMIN_OPENRC_FILE ]
then
  source  $ADMIN_OPENRC_FILE
fi

export PATH=~/openstack/bin/:$PATH
export PS1="[\u@\h \W|\[\e[1;32m\]\$OS_USERNAME.\$OS_PROJECT_NAME\[\e[m\]]\$"
source <(openstack complete)

function o
{
  openstack $@  | cat
}
complete -F _openstack o

##############################################################################
# ovn
export OVN_SB_DB=tcp:10.20.8.32:6642,tcp:10.20.8.33:6642,tcp:10.20.8.34:6642
export OVN_NB_DB=tcp:10.20.8.32:6641,tcp:10.20.8.33:6641,tcp:10.20.8.34:6641
EOF

AS_SYS_USER
