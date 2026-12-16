mkdir -p /srv/samba/{publico,direccion,tecnicos,marketing,desarrollo}
mkdir -p /srv/sfs/{publico,direccion,tecnicos,marketing,desarrollo}

for base in /srv/samba /srv/sfs; do
  chown root:root       $base/publico;    chmod 755 $base/publico
  chown root:direccion  $base/direccion;  chmod 770 $base/direccion
  chown root:tecnicos   $base/tecnicos;   chmod 770 $base/tecnicos
  chown root:marketing  $base/marketing;  chmod 775 $base/marketing
  chown root:desarrollo $base/desarrollo; chmod 770 $base/desarrollo
done

exit
