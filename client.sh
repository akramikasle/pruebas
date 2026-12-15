#!/usr/bin/env bash
# =============================================================
# client.sh - Cliente OpenLDAP con nslcd (Ubuntu Desktop)
# Dominio : servinexa.dom
# Base DN : dc=servinexa,dc=dom
# Servidor: 192.168.1.1
# SIN TLS (solo para laboratorio / red de pruebas)
#
# Uso:
#   sudo ./client.sh
#   sudo ./client.sh [IP_SERVIDOR] [USUARIO_DE_PRUEBA]
# =============================================================
set -euo pipefail

SERVER_IP="${1:-192.168.1.1}"
TEST_USER="${2:-erlantz}"
BASE_DN="dc=servinexa,dc=dom"

if [[ $EUID -ne 0 ]]; then
  echo "Ejecuta este script con sudo o como root." >&2
  exit 1
fi

echo ">>> Servidor: $SERVER_IP"
echo ">>> Base DN:  $BASE_DN"

# ---------- 1. Instalar paquetes ----------
echo ">>> Instalando paquetes..."
export DEBIAN_FRONTEND=noninteractive

# Respuestas previas para que no pregunte nada durante la instalación
debconf-set-selections <<EOF
nslcd nslcd/ldap-uris string ldap://${SERVER_IP}
nslcd nslcd/ldap-base string ${BASE_DN}
libnss-ldapd libnss-ldapd/nsswitch multiselect passwd, group, shadow
EOF

apt-get update -y
apt-get install -y libnss-ldapd libpam-ldapd nslcd ldap-utils

# ---------- 2. Probar conectividad con el servidor ----------
echo ">>> Probando conexión con el servidor LDAP..."
if ! ldapsearch -x -LLL -H "ldap://${SERVER_IP}" -b "$BASE_DN" -s base dn >/dev/null 2>&1; then
  echo "ERROR: no se puede consultar ldap://${SERVER_IP} con base ${BASE_DN}." >&2
  echo "Comprueba la IP y que el servidor esté en marcha (nc -vz ${SERVER_IP} 389)." >&2
  exit 1
fi
echo "    Conexión correcta."

# ---------- 3. Si había SSSD de una prueba anterior, desactivarlo ----------
if systemctl list-unit-files 2>/dev/null | grep -q '^sssd.service'; then
  echo ">>> Desactivando SSSD (para que no interfiera con nslcd)..."
  systemctl disable --now sssd 2>/dev/null || true
  pam-auth-update --remove sss 2>/dev/null || true
fi

# ---------- 4. Configurar nslcd ----------
echo ">>> Escribiendo /etc/nslcd.conf..."
cat > /etc/nslcd.conf <<EOF
# Configuración de nslcd (generada por client.sh)
uid nslcd
gid nslcd

uri ldap://${SERVER_IP}
base ${BASE_DN}

ssl no
tls_reqcert never
EOF

chown root:nslcd /etc/nslcd.conf
chmod 640 /etc/nslcd.conf

# ---------- 5. nsswitch.conf: usar 'ldap' (y quitar 'sss') ----------
echo ">>> Revisando /etc/nsswitch.conf..."
for db in passwd group shadow; do
  if grep -qE "^${db}:" /etc/nsswitch.conf; then
    sed -i -E "/^${db}:/ s/[[:space:]]+sss\b//" /etc/nsswitch.conf
    if ! grep -E "^${db}:" /etc/nsswitch.conf | grep -qw ldap; then
      sed -i "/^${db}:/ s/\$/ ldap/" /etc/nsswitch.conf
      echo "    Añadido 'ldap' a ${db}"
    fi
  else
    echo "${db}: files ldap" >> /etc/nsswitch.conf
  fi
done

# ---------- 6. PAM: autenticación LDAP y creación del home ----------
echo ">>> Activando PAM (ldap) y creación automática del home (mkhomedir)..."
pam-auth-update --enable ldap mkhomedir

# ---------- 7. Arrancar nslcd ----------
echo ">>> Reiniciando nslcd..."
systemctl enable nslcd
systemctl restart nslcd

if command -v nscd >/dev/null 2>&1; then
  nscd -i passwd 2>/dev/null || true
  nscd -i group 2>/dev/null || true
fi

for i in {1..10}; do
  if getent passwd "$TEST_USER" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# ---------- 8. Verificación ----------
echo
echo ">>> Verificando usuario '${TEST_USER}'..."
if getent passwd "$TEST_USER" >/dev/null; then
  getent passwd "$TEST_USER"
  id "$TEST_USER"
  echo
  echo "=============================================================="
  echo " Cliente configurado correctamente"
  echo "=============================================================="
  echo " Usuarios LDAP: erlantz, akram, mohammad, anthony, admin"
  echo " (pedro tiene shell /bin/nologin: no puede iniciar sesión)"
  echo " Contraseña de todos: Abcd*1234"
  echo
  echo " Prueba:           su - ${TEST_USER}"
  echo " En el escritorio: cierra sesión e inicia con ${TEST_USER}"
  echo "                   (si no aparece en la lista, introduce el usuario a mano)"
  echo "=============================================================="
else
  echo "AVISO: no se encontró '${TEST_USER}' con getent." >&2
  echo "Revisa: sudo systemctl status nslcd" >&2
  echo "        sudo journalctl -u nslcd -n 50 --no-pager" >&2
  exit 1
fi
