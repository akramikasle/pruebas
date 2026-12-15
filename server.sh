#!/usr/bin/env bash
# =============================================================
# server.sh - Instala y configura OpenLDAP en Ubuntu Server
# SIN TLS y SIN firewall (solo para laboratorio / red de pruebas)
#
# Uso:
#   sudo ./server.sh
#   sudo DOMAIN=miempresa.local ADMIN_PASS=Secreta1 ./server.sh
# =============================================================
set -euo pipefail

# ---------- Variables (se pueden sobrescribir con variables de entorno) ----------
DOMAIN="${DOMAIN:-example.com}"
ORG="${ORG:-Example}"
ADMIN_PASS="${ADMIN_PASS:-admin1234}"

USER_UID="${USER_UID:-jperez}"
USER_CN="${USER_CN:-Juan Perez}"
USER_GN="${USER_GN:-Juan}"
USER_SN="${USER_SN:-Perez}"
USER_PASS="${USER_PASS:-user1234}"
USER_UIDNUMBER="${USER_UIDNUMBER:-10001}"
GROUP_NAME="${GROUP_NAME:-usuarios}"
GROUP_GID="${GROUP_GID:-10000}"

# ---------- Comprobaciones ----------
if [[ $EUID -ne 0 ]]; then
  echo "Ejecuta este script con sudo o como root." >&2
  exit 1
fi

# Construir el Base DN a partir del dominio (example.com -> dc=example,dc=com)
BASE_DN=""
IFS='.' read -ra PARTS <<< "$DOMAIN"
for p in "${PARTS[@]}"; do
  BASE_DN+="dc=${p},"
done
BASE_DN="${BASE_DN%,}"
ADMIN_DN="cn=admin,${BASE_DN}"

echo ">>> Dominio:  $DOMAIN"
echo ">>> Base DN:  $BASE_DN"
echo ">>> Admin DN: $ADMIN_DN"

# Fichero temporal con la contraseña (evita pasarla en la línea de comandos)
PASSFILE="$(mktemp)"
LDIF="$(mktemp --suffix=.ldif)"
chmod 600 "$PASSFILE" "$LDIF"
trap 'rm -f "$PASSFILE" "$LDIF"' EXIT
printf '%s' "$ADMIN_PASS" > "$PASSFILE"

# ---------- 1. Instalación de slapd (preconfigurado, sin preguntas) ----------
echo ">>> Preconfigurando e instalando slapd..."
export DEBIAN_FRONTEND=noninteractive

preseed() {
  debconf-set-selections <<EOF
slapd slapd/no_configuration boolean false
slapd slapd/domain string ${DOMAIN}
shared/organization string ${ORG}
slapd slapd/password1 password ${ADMIN_PASS}
slapd slapd/password2 password ${ADMIN_PASS}
slapd slapd/internal/adminpw password ${ADMIN_PASS}
slapd slapd/internal/generated_adminpw password ${ADMIN_PASS}
slapd slapd/backend select MDB
slapd slapd/purge_database boolean false
slapd slapd/move_old_database boolean true
EOF
}

apt-get update -y

if dpkg -s slapd >/dev/null 2>&1; then
  # slapd ya instalado: hay que volver a preconfigurar JUSTO antes de reconfigurar,
  # porque debconf borra las contraseñas después de usarlas.
  echo ">>> slapd ya instalado, reconfigurando..."
  preseed
  dpkg-reconfigure -f noninteractive slapd
else
  preseed
  apt-get install -y slapd ldap-utils
fi

# ---------- 2. Escuchar en todas las interfaces ----------
if [[ -f /etc/default/slapd ]]; then
  if grep -q '^SLAPD_SERVICES=' /etc/default/slapd; then
    sed -i 's|^SLAPD_SERVICES=.*|SLAPD_SERVICES="ldap:/// ldapi:///"|' /etc/default/slapd
  else
    echo 'SLAPD_SERVICES="ldap:/// ldapi:///"' >> /etc/default/slapd
  fi
fi

systemctl enable slapd
systemctl restart slapd

# Esperar a que slapd responda por el socket local
for i in {1..15}; do
  if ldapwhoami -Y EXTERNAL -H ldapi:/// -Q >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# ---------- 2b. Forzar la contraseña del admin (a prueba de fallos de debconf) ----------
echo ">>> Fijando la contraseña del administrador..."
ADMIN_HASH="$(slappasswd -s "$ADMIN_PASS")"
ldapmodify -Y EXTERNAL -H ldapi:/// -Q <<EOF
dn: olcDatabase={1}mdb,cn=config
changetype: modify
replace: olcRootPW
olcRootPW: ${ADMIN_HASH}
EOF

# Verificar que el login del admin funciona antes de continuar
if ! ldapwhoami -x -H ldap://localhost -D "$ADMIN_DN" -y "$PASSFILE" >/dev/null 2>&1; then
  echo "ERROR: no se puede autenticar como ${ADMIN_DN}." >&2
  echo "Comprueba el dominio con: sudo slapcat -b cn=config | grep -E 'olcSuffix|olcRootDN'" >&2
  exit 1
fi
echo "    Login de admin correcto."

# ---------- 3. Firewall: desactivar ufw si existe ----------
if command -v ufw >/dev/null 2>&1; then
  echo ">>> Desactivando ufw..."
  ufw --force disable || true
fi

# Esperar a que slapd responda
for i in {1..15}; do
  if ldapsearch -x -H ldap://localhost -b "$BASE_DN" -s base dn >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# ---------- 4. Crear estructura y usuario (idempotente) ----------
entry_exists() {
  ldapsearch -x -H ldap://localhost -D "$ADMIN_DN" -y "$PASSFILE" \
    -b "$1" -s base dn >/dev/null 2>&1
}

add_ldif() {
  ldapadd -x -H ldap://localhost -D "$ADMIN_DN" -y "$PASSFILE" -f "$LDIF"
}

if ! entry_exists "ou=People,${BASE_DN}"; then
  echo ">>> Creando ou=People"
  cat > "$LDIF" <<EOF
dn: ou=People,${BASE_DN}
objectClass: organizationalUnit
ou: People
EOF
  add_ldif
fi

if ! entry_exists "ou=Groups,${BASE_DN}"; then
  echo ">>> Creando ou=Groups"
  cat > "$LDIF" <<EOF
dn: ou=Groups,${BASE_DN}
objectClass: organizationalUnit
ou: Groups
EOF
  add_ldif
fi

if ! entry_exists "cn=${GROUP_NAME},ou=Groups,${BASE_DN}"; then
  echo ">>> Creando grupo ${GROUP_NAME}"
  cat > "$LDIF" <<EOF
dn: cn=${GROUP_NAME},ou=Groups,${BASE_DN}
objectClass: posixGroup
cn: ${GROUP_NAME}
gidNumber: ${GROUP_GID}
EOF
  add_ldif
fi

if ! entry_exists "uid=${USER_UID},ou=People,${BASE_DN}"; then
  echo ">>> Creando usuario ${USER_UID}"
  USER_HASH="$(slappasswd -s "$USER_PASS")"
  cat > "$LDIF" <<EOF
dn: uid=${USER_UID},ou=People,${BASE_DN}
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
uid: ${USER_UID}
cn: ${USER_CN}
sn: ${USER_SN}
givenName: ${USER_GN}
uidNumber: ${USER_UIDNUMBER}
gidNumber: ${GROUP_GID}
homeDirectory: /home/${USER_UID}
loginShell: /bin/bash
userPassword: ${USER_HASH}
EOF
  add_ldif
else
  echo ">>> El usuario ${USER_UID} ya existe, se omite."
fi

# ---------- 5. Resumen ----------
SERVER_IP="$(hostname -I | awk '{print $1}')"
echo
echo "=============================================================="
echo " OpenLDAP configurado correctamente"
echo "=============================================================="
echo " IP del servidor : ${SERVER_IP}"
echo " Dominio         : ${DOMAIN}"
echo " Base DN         : ${BASE_DN}"
echo " Admin DN        : ${ADMIN_DN}"
echo " Contraseña admin: ${ADMIN_PASS}"
echo " Usuario creado  : ${USER_UID} (contraseña: ${USER_PASS})"
echo
echo " Prueba:"
echo "   ldapsearch -x -LLL -H ldap://localhost -b ${BASE_DN} \"(uid=${USER_UID})\""
echo
echo " En el cliente ejecuta:"
echo "   sudo ./client.sh ${SERVER_IP} ${DOMAIN}"
echo "=============================================================="
