#!/bin/bash
# Uso: sudo bash crear_servinexa.sh
set -e

if [ "$EUID" -ne 0 ]; then
    echo "Ejecuta el script con sudo"
    exit 1
fi

WEB=/var/www/servinexa.dom/html
USUARIOS="akram erlantz anthony mohammed max"

# Crea un index.html solo si no existe
crear_index() {
    if [ ! -f "$1/index.html" ]; then
        echo "<h1>$2</h1>" > "$1/index.html"
    fi
    chmod 644 "$1/index.html"
}

# Usuarios y sus public_html
for u in $USUARIOS; do
    if ! id "$u" &>/dev/null; then
        adduser --disabled-password --gecos "" "$u"
    fi
    mkdir -p "/home/$u/public_html"
    crear_index "/home/$u/public_html" "Web de $u"
    chmod 755 "/home/$u" "/home/$u/public_html"
    chown -R "$u:$u" "/home/$u/public_html"
done

# Carpetas de los alias /akram y /akram-pub
mkdir -p /home/akram/html/publico
crear_index /home/akram/html "Akram"
crear_index /home/akram/html/publico "Akram - publico"
chmod 755 /home/akram/html /home/akram/html/publico
chown -R akram:akram /home/akram/html

# Web principal, /secreto y /panel
mkdir -p "$WEB/privado" "$WEB/panel"
crear_index "$WEB" "Servinexa"
crear_index "$WEB/privado" "Zona secreta"
crear_index "$WEB/panel" "Panel"
chmod 755 /var/www/servinexa.dom "$WEB" "$WEB/privado" "$WEB/panel"

# password.txt (comillas simples para que el * se escriba tal cual)
echo 'Abcd*1234' > "$WEB/password.txt"
chown root:www-data "$WEB/password.txt"
chmod 640 "$WEB/password.txt"

echo "Carpetas y ficheros creados."
