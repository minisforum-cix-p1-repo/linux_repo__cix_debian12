#!/bin/bash

# check mount status
if [ -f /etc/docker/daemon.json ]; then
    echo "docker env has done"
    exit 0
fi

# manual mount data partition by fstab
mkdir -p /root/data

# modify docker data root path
echo "modify docker data root path"
mkdir -p /etc/docker
touch /etc/docker/daemon.json
cat <<EOF | tee /etc/docker/daemon.json
{
    "data-root": "/root/data/docker"
}
EOF

echo -e "1\n" | update-alternatives --config iptables

sleep 1
systemctl restart docker
