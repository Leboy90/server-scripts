#!/bin/bash
# ==============================================================
# DIAGNÓSTICO Y OPTIMIZACIÓN DE RED - Server con 2 Gbps
# Ejecutar en el servidor principal (10.0.0.16 o 192.168.122.34)
# ==============================================================
set -e

echo "=========================================="
echo "  DIAGNÓSTICO DE RED - 2 Gbps Internet"
echo "=========================================="
echo ""

# ----- 1. INTERFACES -----
echo "1) INTERFACES DE RED:"
echo "---------------------"
ip -br link show
echo ""
ip -br addr show
echo ""

# ----- 2. BOND STATUS -----
echo "2) ESTADO DEL BOND:"
echo "--------------------"
if [ -f /proc/net/bonding/bond0 ]; then
    cat /proc/net/bonding/bond0
else
    echo "   ⚠ No hay bond configurado - solo estás usando 1 NIC"
fi
echo ""

# ----- 3. VELOCIDAD DE LINK -----
echo "3) VELOCIDAD DE CADA INTERFAZ:"
echo "-------------------------------"
for iface in eno1 enx803f5df0e7a1 eth0 bond0; do
    if [ -d "/sys/class/net/$iface" ]; then
        SPEED=$(cat /sys/class/net/$iface/speed 2>/dev/null || echo "?")
        DUPLEX=$(cat /sys/class/net/$iface/duplex 2>/dev/null || echo "?")
        MTU=$(cat /sys/class/net/$iface/mtu 2>/dev/null || echo "?")
        CARRIER=$(cat /sys/class/net/$iface/carrier 2>/dev/null || echo "0")
        STATE=$(cat /sys/class/net/$iface/operstate 2>/dev/null || echo "?")
        echo "   $iface: ${SPEED}Mbps | $DUPLEX duplex | MTU=$MTU | state=$STATE | carrier=$CARRIER"
    fi
done
echo ""

# ----- 4. DNS -----
echo "4) DNS:"
echo "-------"
cat /etc/resolv.conf
echo ""

# ----- 5. RUTA DEFAULT -----
echo "5) RUTAS:"
echo "---------"
ip route show
echo ""

# ----- 6. FIREWALL -----
echo "6) FIREWALL (ufw):"
echo "-------------------"
ufw status 2>/dev/null || iptables -L -n 2>/dev/null | head -20 || echo "No firewall encontrado"
echo ""

# ----- 7. TEST DE VELOCIDAD -----
echo "7) TEST DE VELOCIDAD:"
echo "----------------------"
echo "   Descargando 25MB desde Cloudflare..."
DL=$(curl -o /dev/null -s -w "%{speed_download}" https://speed.cloudflare.com/__down?bytes=25000000 2>/dev/null)
DL_MBPS=$(echo "scale=1; $DL * 8 / 1000000" | bc 2>/dev/null || echo "?")
echo "   Download: $DL bytes/s (~${DL_MBPS} Mbps)"
echo ""
echo "   Subiendo 5MB a Cloudflare..."
UL=$(dd if=/dev/urandom bs=1M count=5 2>/dev/null | curl -X POST -s -w "%{speed_upload}" --data-binary @- -o /dev/null https://speed.cloudflare.com/__up 2>/dev/null)
UL_MBPS=$(echo "scale=1; $UL * 8 / 1000000" | bc 2>/dev/null || echo "?")
echo "   Upload: $UL bytes/s (~${UL_MBPS} Mbps)"
echo ""

# ----- 8. LATENCIA -----
echo "8) LATENCIA:"
echo "-------------"
for target in 8.8.8.8 1.1.1.1 google.com; do
    RTT=$(ping -c 3 -W 2 "$target" 2>/dev/null | tail -1 | awk -F/ '{print $5}')
    echo "   $target: ${RTT:-timeout}ms"
done
echo ""

# =============================================
#   OPTIMIZACIONES
# =============================================
echo "=========================================="
echo "  APLICANDO OPTIMIZACIONES"
echo "=========================================="
echo ""

# ----- A. MTU JUMBO FRAMES -----
echo "A) Probando Jumbo Frames (MTU 9000)..."
for iface in eno1 enx803f5df0e7a1 bond0; do
    if [ -d "/sys/class/net/$iface" ]; then
        CURRENT_MTU=$(cat /sys/class/net/$iface/mtu 2>/dev/null)
        if [ "$CURRENT_MTU" = "1500" ]; then
            # Probar si la red soporta jumbo
            ip link set "$iface" mtu 9000 2>/dev/null && {
                # Verificar que sigue funcionando
                if ping -c 1 -M do -s 8972 -W 2 8.8.8.8 &>/dev/null; then
                    echo "   $iface: MTU 1500 → 9000 (jumbo frames OK)"
                else
                    ip link set "$iface" mtu 1500
                    echo "   $iface: Jumbo frames no soportado, dejando MTU 1500"
                fi
            } || echo "   $iface: No se pudo cambiar MTU"
        else
            echo "   $iface: MTU ya es $CURRENT_MTU"
        fi
    fi
done
echo ""

# ----- B. TCP TUNING -----
echo "B) Optimizando TCP para 2 Gbps..."

# Buffer sizes para alto throughput
sysctl -w net.core.rmem_max=67108864 2>/dev/null
sysctl -w net.core.wmem_max=67108864 2>/dev/null
sysctl -w net.ipv4.tcp_rmem="4096 87380 33554432" 2>/dev/null
sysctl -w net.ipv4.tcp_wmem="4096 65536 33554432" 2>/dev/null

# Window scaling
sysctl -w net.ipv4.tcp_window_scaling=1 2>/dev/null

# TCP Fast Open
sysctl -w net.ipv4.tcp_fastopen=3 2>/dev/null

# BBR congestion control (mejor para alta velocidad)
if modprobe tcp_bbr 2>/dev/null; then
    sysctl -w net.core.default_qdisc=fq 2>/dev/null
    sysctl -w net.ipv4.tcp_congestion_control=bbr 2>/dev/null
    echo "   TCP BBR activado (mejor para 2 Gbps)"
else
    echo "   BBR no disponible, usando cubic"
fi

# Backlog
sysctl -w net.core.netdev_max_backlog=5000 2>/dev/null
sysctl -w net.core.somaxconn=4096 2>/dev/null

echo "   TCP optimizado para alto throughput"
echo ""

# ----- C. DNS RÁPIDO -----
echo "C) Configurando DNS rápido..."
if ! grep -q "1.1.1.1" /etc/resolv.conf 2>/dev/null; then
    cp /etc/resolv.conf /etc/resolv.conf.backup
    cat > /etc/resolv.conf << 'DNSEOF'
nameserver 1.1.1.1
nameserver 8.8.8.8
nameserver 1.0.0.1
DNSEOF
    echo "   DNS cambiado a Cloudflare + Google"
else
    echo "   DNS ya tiene 1.1.1.1 - OK"
fi
echo ""

# ----- D. HACER CAMBIOS PERMANENTES -----
echo "D) Guardando config TCP permanente..."
cat > /etc/sysctl.d/99-network-performance.conf << 'SYSEOF'
# Optimización de red para 2 Gbps
net.core.rmem_max = 67108864
net.core.wmem_max = 67108864
net.ipv4.tcp_rmem = 4096 87380 33554432
net.ipv4.tcp_wmem = 4096 65536 33554432
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_fastopen = 3
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.netdev_max_backlog = 5000
net.core.somaxconn = 4096
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_timestamps = 1
net.ipv4.tcp_sack = 1
SYSEOF
echo "   Guardado en /etc/sysctl.d/99-network-performance.conf"
echo ""

# ----- E. BOND CORRECTO -----
echo "E) Verificando bond..."
if [ -f /etc/netplan/99-bond.yaml ]; then
    CURRENT_MODE=$(grep "mode:" /etc/netplan/99-bond.yaml 2>/dev/null | awk '{print $2}')
    if [ "$CURRENT_MODE" = "active-backup" ]; then
        echo "   ⚠ Bond en active-backup (solo 1 NIC activo = max 1 Gbps)"
        echo "   Cambiando a balance-alb (2 NICs = ~2 Gbps)..."
        sed -i 's/mode: active-backup/mode: balance-alb/' /etc/netplan/99-bond.yaml
        netplan apply 2>/dev/null && echo "   Bond actualizado a balance-alb" || echo "   Error aplicando netplan"
    elif [ "$CURRENT_MODE" = "balance-alb" ]; then
        echo "   Bond ya en balance-alb - OK"
    else
        echo "   Bond en modo: $CURRENT_MODE"
    fi
else
    echo "   No hay bond configurado en netplan"
    echo "   Si tienes 2 NICs, ejecuta setup-bond.sh primero"
fi
echo ""

# ----- TEST FINAL -----
echo "=========================================="
echo "  TEST FINAL DE VELOCIDAD"
echo "=========================================="
echo ""
echo "Descargando 50MB..."
DL2=$(curl -o /dev/null -s -w "%{speed_download}" https://speed.cloudflare.com/__down?bytes=50000000 2>/dev/null)
DL2_MBPS=$(echo "scale=1; $DL2 * 8 / 1000000" | bc 2>/dev/null || echo "?")
echo "   Download: $DL2 bytes/s (~${DL2_MBPS} Mbps)"
echo ""
echo "=========================================="
echo "  RESUMEN"
echo "=========================================="
echo ""
echo "  TCP:    BBR + buffers optimizados"
echo "  DNS:    Cloudflare 1.1.1.1"
echo "  Bond:   balance-alb (si aplica)"
echo "  Antes:  ~${DL_MBPS} Mbps"
echo "  Ahora:  ~${DL2_MBPS} Mbps"
echo ""
echo "  Si aún no llegas a 2 Gbps, revisa:"
echo "  - Que el cable sea Cat6/Cat6a"
echo "  - Que el router Xfinity tenga puertos 2.5GbE"
echo "  - Que tu NIC soporte más de 1 Gbps (ethtool eno1)"
echo ""
