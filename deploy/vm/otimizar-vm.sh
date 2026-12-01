#!/bin/bash
# Deixa a VM intranet-server dedicada a hospedar a Intranet e ao desenvolvimento do projeto.
# Decisão: docs/decisoes/0009-ambientes-na-vm.md. Guia: docs/ambientes.md.
#
# Rode UMA vez, como fceconti, depois de tirar um snapshot da VM no Proxmox:
#     bash ~/deploy-vm/otimizar-vm.sh
# Pede a senha do sudo. Cada etapa que remove ou instala pacotes mostra a lista e pede confirmação.
# Não mexe nos dados da produção (/var/www/html/Intranet) nem no conteúdo de Intranet-dev.
set -euo pipefail

AQUI="$(cd "$(dirname "$0")" && pwd)"
export LC_ALL=C.UTF-8
etapa() { printf '\n==== %s\n' "$*"; }
pare()  { printf '\nPARADO: %s\nNada desta etapa foi aplicado.\n' "$*" >&2; exit 1; }

# Pacotes que NUNCA podem sair (a simulação da remoção do desktop levava o sudo junto).
ESSENCIAIS='sudo openssh-server openssh-client network-manager apache2 apache2-bin libapache2-mod-php8.4
 php8.4-cli php8.4-common php8.4-sqlite3 php8.4-mbstring php8.4-zip php8.4-xml php8.4-curl php8.4-intl
 php8.4-bcmath php8.4-gd php8.4-opcache php8.4-readline git sqlite3 unzip qemu-guest-agent nftables
 locales ca-certificates task-brazilian-portuguese task-ssh-server'
PADRAO_ESSENCIAL='^(sudo|openssh-server|network-manager|apache2|apache2-bin|libapache2-mod-php8\.4|php8\.4-[a-z0-9]+|git|sqlite3|unzip|qemu-guest-agent|nftables|systemd|systemd-sysv|dbus|ifupdown|ca-certificates|locales|linux-image-amd64|grub-pc|grub-efi-amd64)$'

# Desktop e serviços de estação de trabalho; o resto sai pelo autoremove.
DESKTOP='task-desktop task-gnome-desktop task-brazilian-portuguese-desktop gnome-shell gdm3
 xserver-xorg-core xwayland firefox-esr libreoffice-core libreoffice-common cups cups-daemon
 cups-browsed cups-filters avahi-daemon modemmanager bluez fwupd packagekit'

# ------------------------------------------------------------------------------------------
etapa "0/7  Conferências"
[ "$(id -un)" = fceconti ] || pare "rode como fceconti (não como root)."
grep -q '^13' /etc/debian_version || pare "esperado Debian 13 (trixie)."
for f in apache/intranet-dev.conf apache/intranet-protecao.conf; do
  [ -f "$AQUI/$f" ] || pare "falta $AQUI/$f"
done
echo "Você tirou um snapshot desta VM no Proxmox? Digite SIM para continuar:"
read -r resp; [ "$resp" = SIM ] || pare "sem snapshot confirmado."
sudo -v

# ------------------------------------------------------------------------------------------
etapa "1/7  Repositório de segurança do Debian"
if grep -rqsE 'security\.debian\.org.*trixie-security|trixie-security' /etc/apt/sources.list /etc/apt/sources.list.d/; then
  echo "já configurado"
else
  echo 'deb http://security.debian.org/debian-security trixie-security main non-free-firmware' \
    | sudo tee /etc/apt/sources.list.d/debian-security.list
fi
sudo apt-get update

# ------------------------------------------------------------------------------------------
etapa "2/7  Atualizar o sistema (inclui PHP e Apache: o site pode piscar por alguns segundos)"
sudo apt-get full-upgrade

# ------------------------------------------------------------------------------------------
etapa "3/7  Atualizações automáticas de segurança e firewall"
sudo apt-get install unattended-upgrades ufw
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
  | sudo tee /etc/apt/apt.conf.d/20auto-upgrades
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp   comment 'SSH'
sudo ufw allow 80/tcp   comment 'Intranet producao'
sudo ufw allow 8080/tcp comment 'Intranet desenvolvimento'
sudo ufw --force enable
sudo ufw status verbose

# ------------------------------------------------------------------------------------------
etapa "4/7  Remover o ambiente gráfico (simulação primeiro)"
# shellcheck disable=SC2086
sudo apt-mark manual $ESSENCIAIS >/dev/null
INSTALADOS=""
for p in $DESKTOP; do
  dpkg-query -W -f='${db:Status-Abbrev}' "$p" 2>/dev/null | grep -q '^ii' && INSTALADOS="$INSTALADOS $p"
done
if [ -z "$INSTALADOS" ]; then
  echo "nada de desktop instalado"
else
  # shellcheck disable=SC2086
  SIM="$(apt-get -s --auto-remove purge $INSTALADOS)"
  SAIRIAM="$(printf '%s\n' "$SIM" | awk '/^(Remv|Purg) /{print $2}' | sort -u)"
  ENTRARIAM="$(printf '%s\n' "$SIM" | awk '/^Inst /{print $2}')"
  PERIGO="$(printf '%s\n' "$SAIRIAM" | grep -E "$PADRAO_ESSENCIAL" || true)"
  [ -z "$PERIGO" ] || pare "a remoção levaria pacotes essenciais: $(echo $PERIGO)"
  echo "Sairiam $(printf '%s\n' "$SAIRIAM" | wc -l) pacotes. Entrariam: ${ENTRARIAM:-nenhum}"
  # shellcheck disable=SC2086
  sudo apt-get --auto-remove purge $INSTALADOS
fi
sudo systemctl set-default multi-user.target
sudo apt-get autoremove --purge
sudo apt-get clean

# ------------------------------------------------------------------------------------------
etapa "5/7  Apache: proteções gerais e site de desenvolvimento na porta 8080"
sudo install -m 644 "$AQUI/apache/intranet-protecao.conf" /etc/apache2/conf-available/intranet-protecao.conf
sudo install -m 644 "$AQUI/apache/intranet-dev.conf" /etc/apache2/sites-available/intranet-dev.conf
sudo a2enmod -q rewrite headers
sudo a2enconf -q intranet-protecao
if [ -e /etc/apache2/sites-enabled/intranet-nova.conf ]; then sudo a2dissite -q intranet-nova; fi
if [ -e /etc/apache2/sites-available/intranet-nova.conf ]; then
  mkdir -p "$HOME/arquivo"
  sudo mv /etc/apache2/sites-available/intranet-nova.conf "$HOME/arquivo/intranet-nova.conf.desativado"
fi
sudo a2ensite -q intranet-dev
if ! sudo apache2ctl configtest; then
  sudo a2disconf -q intranet-protecao; sudo a2dissite -q intranet-dev
  pare "configtest falhou; proteções e site desligados de novo (o Apache não foi recarregado)."
fi
sudo systemctl reload apache2
if [ -d /var/www/html/Intranet-nova ] && [ -z "$(ls -A /var/www/html/Intranet-nova)" ]; then
  sudo rmdir /var/www/html/Intranet-nova
fi

# ------------------------------------------------------------------------------------------
etapa "6/7  Limpar versões antigas do VS Code remoto (mantém a mais nova)"
SERV="$HOME/.vscode-server/cli/servers"
if [ -d "$SERV" ]; then
  # shellcheck disable=SC2012
  ls -1dt "$SERV"/Stable-*/ 2>/dev/null | tail -n +2 | while read -r d; do
    if pgrep -f "$d" >/dev/null; then echo "em uso, mantido: $d"; else rm -rf "$d"; echo "removido: $d"; fi
  done
fi

# ------------------------------------------------------------------------------------------
etapa "7/7  Conferência"
code() { php -r '$c=stream_context_create(["http"=>["method"=>"HEAD","ignore_errors"=>true,"follow_location"=>0,"timeout"=>5]]); @file_get_contents($argv[1],false,$c); echo substr($http_response_header[0] ?? "sem resposta", 9);' "$1"; }
printf '  %-38s %s\n' "produção /Intranet/ (esperado 200)" "$(code http://127.0.0.1/Intranet/)"
printf '  %-38s %s\n' "/Intranet/database.db (esperado 403)" "$(code http://127.0.0.1/Intranet/database.db)"
printf '  %-38s %s\n' "/Intranet/.git/HEAD (esperado 403)" "$(code http://127.0.0.1/Intranet/.git/HEAD)"
printf '  %-38s %s\n' "/database.db (esperado 403)" "$(code http://127.0.0.1/database.db)"
printf '  %-38s %s\n' "/Intranet-dev/ (esperado 403)" "$(code http://127.0.0.1/Intranet-dev/)"
printf '  %-38s %s\n' "porta 8080 / (esperado 302)" "$(code http://127.0.0.1:8080/)"
php -m | grep -ciE '^(dom|xml|curl|intl|bcmath)$' | sed 's/^/  extensões PHP da nova stack (esperado 5): /'
df -h / | awk 'NR==2 {print "  disco usado: " $3 " de " $2}'
if [ -f /var/run/reboot-required ]; then
  echo
  echo "É preciso reiniciar (kernel ou bibliotecas novas). Quando puder: sudo reboot"
fi
echo
echo "Pronto."
