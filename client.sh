#!/usr/bin/env bash
# =============================================================
# client.sh - Configura Ubuntu Desktop como cliente OpenLDAP (SSSD)
# SIN TLS (solo para laboratorio / red de pruebas)
#
# Uso:
#   sudo ./client.sh <IP_SERVIDOR> <DOMINIO> [USUARIO_DE_PRUEBA]
# Ejemplo:
#   sudo ./client.sh 192.168.1.10 example.com jperez
# =============================================================
set -euo pipefail

SERVER_IP="${1:-}"
DOMAIN="${2:-example.com}"
TEST_USER="${3:-jperez}"

if [[ $EUID -ne 0 ]]; then
  echo "Ejecuta este script con sudo o como root." >&2
  exit 1
fi

if [[ -z "$SERVER_IP" ]]; then
  echo "Uso: sudo $0 <IP_SERVIDOR> <DOMINIO> [USUARIO_DE_PRUEBA]" >&2
  exit 1
fi

# Construir el Base DN (example.com -> dc=example,dc=com)
BASE_DN=""
IFS='.' read -ra PARTS <<< "$DOMAIN"
for p in "${PARTS[@]}"; do
  BASE_DN+="dc=${p},"
done
BASE_DN="${BASE_DN%,}"

echo ">>> Servidor: $SERVER_IP"
echo ">>> Base DN:  $BASE_DN"

# ---------- 1. Instalar paquetes ----------
echo ">>> Instalando paquetes..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y sssd-ldap sssd-tools libnss-sss libpam-sss ldap-utils

# ---------- 2. Probar conectividad con el servidor ----------
echo ">>> Probando conexión con el servidor LDAP..."
if ! ldapsearch -x -LLL -H "ldap://${SERVER_IP}" -b "$BASE_DN" -s base dn >/dev/null 2>&1; then
  echo "ERROR: no se puede consultar ldap://${SERVER_IP} con base ${BASE_DN}." >&2
  echo "Comprueba la IP, el dominio y que el servidor esté en marcha (nc -vz ${SERVER_IP} 389)." >&2
  exit 1
fi
echo "    Conexión correcta."

# ---------- 3. Configurar SSSD ----------
echo ">>> Escribiendo /etc/sssd/sssd.conf..."
mkdir -p /etc/sssd
cat > /etc/sssd/sssd.conf <<EOF
[sssd]
config_file_version = 2
services = nss, pam
domains = LDAP

[domain/LDAP]
id_provider = ldap
auth_provider = ldap
ldap_uri = ldap://${SERVER_IP}
ldap_search_base = ${BASE_DN}
cache_credentials = True
ldap_id_use_start_tls = False
ldap_tls_reqcert = never
ldap_auth_disable_tls_never_use_in_production = true
EOF

chown root:root /etc/sssd/sssd.conf
chmod 600 /etc/sssd/sssd.conf

# ---------- 4. nsswitch.conf: asegurar 'sss' ----------
echo ">>> Revisando /etc/nsswitch.conf..."
for db in passwd group shadow; do
  if grep -qE "^${db}:" /etc/nsswitch.conf; then
    if ! grep -E "^${db}:" /etc/nsswitch.conf | grep -qw sss; then
      sed -i "/^${db}:/ s/\$/ sss/" /etc/nsswitch.conf
      echo "    Añadido 'sss' a ${db}"
    fi
  else
    echo "${db}: files sss" >> /etc/nsswitch.conf
  fi
done

# ---------- 5. PAM: crear home automáticamente ----------
echo ">>> Activando creación automática del home (mkhomedir)..."
pam-auth-update --enable mkhomedir

# ---------- 6. Arrancar SSSD ----------
echo ">>> Reiniciando SSSD..."
systemctl enable sssd
systemctl restart sssd
sss_cache -E >/dev/null 2>&1 || true
for i in {1..10}; do
  if getent passwd "$TEST_USER" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# ---------- 7. Verificación ----------
echo
echo ">>> Verificando usuario '${TEST_USER}'..."
if getent passwd "$TEST_USER" >/dev/null; then
  getent passwd "$TEST_USER"
  id "$TEST_USER"
  echo
  echo "=============================================================="
  echo " Cliente configurado correctamente"
  echo "=============================================================="
  echo " Prueba:        su - ${TEST_USER}"
  echo " En el escritorio: cierra sesión e inicia con ${TEST_USER}"
  echo "                   (si no aparece en la lista, introduce el usuario a mano)"
  echo "=============================================================="
else
  echo "AVISO: no se encontró '${TEST_USER}' con getent." >&2
  echo "Revisa: sudo journalctl -u sssd -n 50 --no-pager" >&2
  exit 1
fi
