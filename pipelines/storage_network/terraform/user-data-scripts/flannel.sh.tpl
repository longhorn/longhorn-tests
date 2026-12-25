#!/bin/bash
STORAGE_NETWORK_PREFIX="192.168"
STORAGE_NETWORK_PREFIX_V6="fd00:168"
# a second, independent network (IPv4 and IPv6), used for testing a per-volume endpoint network
# (endpoint-network-for-rwx-volume and the StorageClass endpointNetwork parameter).
# it has its own subnet file, so pods on it get 172.16.<n>.x addresses, not 192.168.<n>.x
SECOND_NETWORK_PREFIX="172.16"
SECOND_NETWORK_PREFIX_V6="fd00:172"

ETH1_IP=`ip a | grep eth1 | grep -Eo 'inet (addr:)?([0-9]*\.){3}[0-9]*'  | awk '{print $2}'`

count=1
for n in ${N1} ${N2} ${N3}; do
    [[ $ETH1_IP != $n ]] && ((count=count+1)) && continue

    NET=$count
    break
done

cat << EOF | sudo tee -a /run/flannel/multus-subnet-$STORAGE_NETWORK_PREFIX.0.0.env
FLANNEL_NETWORK=$STORAGE_NETWORK_PREFIX.0.0/16
FLANNEL_SUBNET=$STORAGE_NETWORK_PREFIX.$NET.0/24
FLANNEL_MTU=${mtu}
FLANNEL_IPMASQ=true
EOF

cat << EOF | sudo tee -a /run/flannel/multus-subnet-$STORAGE_NETWORK_PREFIX_V6.0.0.env
FLANNEL_NETWORK=$STORAGE_NETWORK_PREFIX_V6::/48
FLANNEL_SUBNET=$STORAGE_NETWORK_PREFIX_V6:$NET::/64
FLANNEL_MTU=${mtu}
FLANNEL_IPMASQ=false
EOF

cat << EOF | sudo tee -a /run/flannel/multus-subnet-$SECOND_NETWORK_PREFIX.0.0.env
FLANNEL_NETWORK=$SECOND_NETWORK_PREFIX.0.0/16
FLANNEL_SUBNET=$SECOND_NETWORK_PREFIX.$NET.0/24
FLANNEL_MTU=${mtu}
FLANNEL_IPMASQ=true
EOF

cat << EOF | sudo tee -a /run/flannel/multus-subnet-$SECOND_NETWORK_PREFIX_V6.0.0.env
# a /32, so the network contains the per-node /64 subnets (fd00:172:<n>::/64)
FLANNEL_NETWORK=$SECOND_NETWORK_PREFIX_V6::/32
FLANNEL_SUBNET=$SECOND_NETWORK_PREFIX_V6:$NET::/64
FLANNEL_MTU=${mtu}
FLANNEL_IPMASQ=false
EOF
