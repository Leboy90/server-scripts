#!/bin/bash
# Script para crear un bond (agregación) de dos interfaces Ethernet

set -e

echo "🔗 Creando bond de interfaces Ethernet..."

# Crear archivo de configuración Netplan
sudo tee /etc/netplan/99-bond.yaml > /dev/null << 'EOF'
network:
  version: 2
  renderer: networkd
  ethernets:
    eno1:
      dhcp4: no
      dhcp6: no
    enx803f5df0e7a1:
      dhcp4: no
      dhcp6: no
  bonds:
    bond0:
      dhcp4: yes
      dhcp6: yes
      interfaces:
        - eno1
        - enx803f5df0e7a1
      parameters:
        mode: balance-alb
        mii-monitor-interval: 100
EOF

echo "✅ Archivo de configuración creado"
echo "📋 Contenido:"
cat /etc/netplan/99-bond.yaml
echo ""
echo "⚠️  Para aplicar los cambios, ejecuta:"
echo "   sudo netplan apply"
echo ""
echo "Luego verifica con:"
echo "   ip link show bond0"
echo "   ip addr show bond0"
