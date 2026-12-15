#!/usr/bin/env bash
# =============================================================
# server.sh - Instala y configura SOLO OpenLDAP (Ubuntu Server)
# Dominio : servinexa.dom
# Base DN : dc=servinexa,dc=dom
# Admin   : cn=admin,dc=servinexa,dc=dom
# IP      : 192.168.1.1
# SIN TLS y SIN firewall (solo para laboratorio / red de pruebas)
#
# Uso:
#   sudo ./server.sh
# =============================================================
set -euo pipefail

# ---------- Variables ----------
DOMAIN="servinexa.dom"
BASE_DN="dc=servinexa,dc=dom"
ORG="Servinexa"
SERVER_IP="192.168.1.1"
ADMIN_PASS="${ADMIN_PASS:-Abcd*1234}"
ADMIN_DN="cn=admin,${BASE_DN}"

# ---------- Comprobaciones ----------
if [[ $EUID -ne 0 ]]; then
  echo "Ejecuta este script con sudo o como root." >&2
  exit 1
fi

if ! hostname -I | tr ' ' '\n' | grep -qx "$SERVER_IP"; then
  echo "AVISO: esta máquina no tiene la IP ${SERVER_IP}. Sus IPs son: $(hostname -I)"
  echo "       El servidor funcionará igualmente, pero revisa la red."
fi

echo ">>> Dominio:  $DOMAIN"
echo ">>> Base DN:  $BASE_DN"
echo ">>> Admin DN: $ADMIN_DN"

# Ficheros temporales (contraseña y LDIF); se borran al terminar
PASSFILE="$(mktemp)"
LDIF="$(mktemp --suffix=.ldif)"
chmod 600 "$PASSFILE" "$LDIF"
trap 'rm -f "$PASSFILE" "$LDIF"' EXIT
printf '%s' "$ADMIN_PASS" > "$PASSFILE"

# ---------- 1. Instalación de slapd (preconfigurado, sin preguntas) ----------
echo ">>> Instalando slapd..."
export DEBIAN_FRONTEND=noninteractive

preseed() {
  debconf-set-selections <<EOF
slapd slapd/no_configuration boolean false
slapd slapd/domain string ${DOMAIN}
slapd shared/organization string ${ORG}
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
  # Ya instalado: volver a preconfigurar JUSTO antes de reconfigurar,
  # porque debconf borra las contraseñas después de usarlas.
  echo ">>> slapd ya instalado, reconfigurando (la base anterior se mueve a /var/backups)..."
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

# ---------- 3. Fijar la contraseña del admin (a prueba de fallos de debconf) ----------
echo ">>> Fijando la contraseña del administrador..."
ADMIN_HASH="$(slappasswd -s "$ADMIN_PASS")"
ldapmodify -Y EXTERNAL -H ldapi:/// -Q <<EOF
dn: olcDatabase={1}mdb,cn=config
changetype: modify
replace: olcRootPW
olcRootPW: ${ADMIN_HASH}
EOF

if ! ldapwhoami -x -H ldap://localhost -D "$ADMIN_DN" -y "$PASSFILE" >/dev/null 2>&1; then
  echo "ERROR: no se puede autenticar como ${ADMIN_DN}." >&2
  echo "Comprueba el dominio con: sudo slapcat -b cn=config | grep -E 'olcSuffix|olcRootDN'" >&2
  exit 1
fi
echo "    Login de admin correcto."

# ---------- 4. Firewall: desactivar ufw si existe ----------
if command -v ufw >/dev/null 2>&1; then
  echo ">>> Desactivando ufw..."
  ufw --force disable || true
fi

# ---------- 5. Cargar usuarios y grupos (servinexa.ldif) ----------
if ldapsearch -x -H ldap://localhost -D "$ADMIN_DN" -y "$PASSFILE" \
     -b "ou=people,${BASE_DN}" -s base dn >/dev/null 2>&1; then
  echo ">>> ou=people ya existe: se omite la carga del LDIF."
else
  echo ">>> Cargando usuarios y grupos..."
cat > "$LDIF" <<'LDIF_EOF'
# ==========================================
# UNIDAD ORGANIZATIVA
# ==========================================

dn: ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: organizationalUnit
ou: people

# ==========================================
# GRUPOS (posixGroup)
# ==========================================

dn: cn=direccion,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: posixGroup
cn: direccion
gidNumber: 5001
memberUid: erlantz

dn: cn=tecnicos,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: posixGroup
cn: tecnicos
gidNumber: 5002
memberUid: akram
memberUid: mohammad

dn: cn=marketing,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: posixGroup
cn: marketing
gidNumber: 5003
memberUid: pedro

dn: cn=desarrollo,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: posixGroup
cn: desarrollo
gidNumber: 5004
memberUid: anthony

dn: cn=administradores,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: posixGroup
cn: administradores
gidNumber: 5005
memberUid: admin

# ==========================================
# USUARIOS (inetOrgPerson + posixAccount)
# ==========================================

dn: uid=erlantz,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
cn: erlantz
sn: erlantz
uid: erlantz
uidNumber: 10001
gidNumber: 5001
homeDirectory: /home/erlantz
loginShell: /bin/bash
userPassword: {CLEARTEXT}Abcd*1234

dn: uid=akram,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
cn: akram
sn: akram
uid: akram
uidNumber: 10002
gidNumber: 5002
homeDirectory: /home/akram
loginShell: /bin/bash
userPassword: {CLEARTEXT}Abcd*1234

dn: uid=mohammad,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
cn: mohammad
sn: mohammad
uid: mohammad
uidNumber: 10003
gidNumber: 5002
homeDirectory: /home/mohammad
loginShell: /bin/bash
userPassword: {CLEARTEXT}Abcd*1234

dn: uid=pedro,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
cn: pedro
sn: pedro
uid: pedro
uidNumber: 10004
gidNumber: 5003
homeDirectory: /home/pedro
loginShell: /bin/nologin
userPassword: {CLEARTEXT}Abcd*1234

dn: uid=anthony,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
cn: anthony
sn: anthony
uid: anthony
uidNumber: 10005
gidNumber: 5004
homeDirectory: /home/anthony
loginShell: /bin/bash
userPassword: {CLEARTEXT}Abcd*1234

dn: uid=admin,ou=people,dc=servinexa,dc=dom
objectClass: top
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
cn: admin
sn: admin
uid: admin
uidNumber: 10006
gidNumber: 5005
homeDirectory: /home/admin
userPassword: {CLEARTEXT}Abcd*1234
LDIF_EOF

  # slapd no reconoce {CLEARTEXT} al validar el login (el bind falla con error 49),
  # así que cada contraseña {CLEARTEXT}xxx se convierte a {SSHA} antes de cargarla.
  echo ">>> Convirtiendo contraseñas {CLEARTEXT} a {SSHA}..."
  HASHED="$(mktemp --suffix=.ldif)"
  chmod 600 "$HASHED"
  TEST_PASS=""
  while IFS= read -r line; do
    if [[ "$line" == "userPassword: {CLEARTEXT}"* ]]; then
      plain="${line#"userPassword: {CLEARTEXT}"}"
      [[ -z "$TEST_PASS" ]] && TEST_PASS="$plain"
      printf 'userPassword: %s\n' "$(slappasswd -s "$plain")"
    else
      printf '%s\n' "$line"
    fi
  done < "$LDIF" > "$HASHED"
  mv "$HASHED" "$LDIF"

  ldapadd -x -H ldap://localhost -D "$ADMIN_DN" -y "$PASSFILE" -f "$LDIF"
fi

# ---------- 5b. Probar el login de un usuario normal ----------
if [[ -n "${TEST_PASS:-}" ]]; then
  echo ">>> Probando login de erlantz con su contraseña..."
  if ldapwhoami -x -H ldap://localhost \
       -D "uid=erlantz,ou=people,${BASE_DN}" -w "$TEST_PASS" >/dev/null 2>&1; then
    echo "    Login de erlantz correcto."
  else
    echo "ERROR: erlantz no puede autenticarse con su contraseña." >&2
    exit 1
  fi
fi

# ---------- 6. Verificación ----------
echo
echo ">>> Usuarios cargados:"
ldapsearch -x -LLL -H ldap://localhost -b "ou=people,${BASE_DN}" \
  "(objectClass=posixAccount)" uid uidNumber gidNumber | grep -E '^(uid|uidNumber|gidNumber):' || true
echo
echo ">>> Grupos cargados:"
ldapsearch -x -LLL -H ldap://localhost -b "ou=people,${BASE_DN}" \
  "(objectClass=posixGroup)" cn gidNumber | grep -E '^(cn|gidNumber):' || true

# ---------- 7. Resumen ----------
echo
echo "=============================================================="
echo " OpenLDAP configurado correctamente"
echo "=============================================================="
echo " IP del servidor : ${SERVER_IP}"
echo " Dominio         : ${DOMAIN}"
echo " Base DN         : ${BASE_DN}"
echo " Admin DN        : ${ADMIN_DN}"
echo " Contraseña admin: ${ADMIN_PASS}"
echo " Usuarios        : erlantz, akram, mohammad, pedro, anthony, admin"
echo " Contraseña usuarios: Abcd*1234"
echo
echo " Prueba:"
echo "   ldapsearch -x -LLL -H ldap://localhost -b ${BASE_DN} \"(uid=erlantz)\""
echo
echo " En el cliente ejecuta:"
echo "   sudo ./client.sh"
echo "=============================================================="
