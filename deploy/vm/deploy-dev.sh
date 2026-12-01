#!/bin/bash
# Coloca um commit do GitHub no ambiente de DESENVOLVIMENTO da VM (/var/www/html/Intranet-dev).
# Decisão: docs/decisoes/0009-ambientes-na-vm.md. Guia: docs/ambientes.md.
#
# Não rode à mão: quem chama é o deploy-dev.ps1, no computador de desenvolvimento, que compila o
# front no mesmo commit e envia o pacote antes. Ele manda ESTE arquivo pela entrada padrão, para
# que o deploy de um commit antigo (sem esta pasta deploy/) também funcione:
#     ssh fceconti@vm bash -s -- <sha> <pacote-do-front.tar.gz> [ref] < deploy-dev.sh
#
# Roda como fceconti, sem senha: usa só o sudo liberado para chown/chmod em /var/www/html.
set -euo pipefail

SHA="${1:?informe o commit (sha completo)}"
PACOTE="${2:?informe o pacote do front (.tar.gz)}"
REF="${3:-$SHA}"
# As variáveis INTRANET_DEV_* só existem para ensaiar o script numa pasta e porta temporárias.
DIR="${INTRANET_DEV_DIR:-/var/www/html/Intranet-dev}"
API="$DIR/api"
BANCO="$API/storage/app/intranet-dev.sqlite"
COMPOSER="$HOME/bin/composer"
URL="${INTRANET_DEV_URL:-http://192.168.30.8:8080}"
HOSTPORTA="${URL#http://}"

# Diferenças do .env do desenvolvimento em relação ao api/.env.example (o resto vem dele).
# APP_ENV=production de propósito: o desenvolvimento ensaia a configuração da produção
# (sem debug, caches ligados); o banco e o cookie são próprios deste ambiente.
ENV_DEV="APP_NAME=\"Intranet FCECON (desenvolvimento)\"
APP_ENV=production
APP_DEBUG=false
APP_URL=$URL
LOG_LEVEL=info
DB_CONNECTION=sqlite
DB_DATABASE=$BANCO
SESSION_COOKIE=intranet_dev_session
SESSION_SECURE_COOKIE=false
SANCTUM_STATEFUL_DOMAINS=$HOSTPORTA
INTRANET_TRUSTED_PROXIES="

etapa() { printf '\n== %s\n' "$*"; }
pare()  { printf '\nPARADO: %s\n' "$*" >&2; exit 1; }
permissoes() {
  # O Apache (www-data) escreve em storage/ e bootstrap/cache; fceconti continua dono.
  # O sudo sem senha só vale dentro de /var/www/html (fora dele, no ensaio, basta o chmod).
  case "$DIR" in
    /var/www/html/*)
      sudo -n /usr/bin/chown -R fceconti:www-data "$API/storage" "$API/bootstrap/cache"
      sudo -n /usr/bin/chmod -R ug+rwX,o-rwx "$API/storage" "$API/bootstrap/cache"
      # .env com 640: o grupo www-data lê, os outros usuários da VM não.
      [ -f "$API/.env" ] && sudo -n /usr/bin/chown fceconti:www-data "$API/.env"
      true ;;
    *) chmod -R ug+rwX "$API/storage" "$API/bootstrap/cache" ;;
  esac
}
http() { php -r '$c=stream_context_create(["http"=>["ignore_errors"=>true,"follow_location"=>0,"timeout"=>10,"header"=>"Accept: application/json"]]); @file_get_contents($argv[1],false,$c); echo substr($http_response_header[0] ?? "sem resposta", 9, 3);' "$1"; }

etapa "Conferências"
[ "$(id -un)" = fceconti ] || pare "rode como fceconti."
[ -d "$DIR/.git" ] || pare "$DIR não é um clone do repositório (rode preparar-intranet-dev.sh)."
[ -f "$PACOTE" ] || pare "pacote do front não encontrado: $PACOTE"
[ -x "$COMPOSER" ] || pare "composer não encontrado em $COMPOSER"
for e in dom xml pdo_sqlite mbstring; do php -m | grep -qix "$e" || pare "falta a extensão PHP $e"; done

etapa "Código: $REF ($SHA)"
cd "$DIR"
[ -d "$API/storage" ] && permissoes
git fetch --prune --tags origin
git cat-file -e "$SHA^{commit}" 2>/dev/null || pare "commit $SHA não existe no GitHub (falta push?)."
ANTES="$(git rev-parse HEAD)"
# Mudanças feitas à mão na VM são descartadas: o ambiente é sempre o commit pedido.
git checkout --force --detach "$SHA"
git clean -fd -q
[ -d "$API" ] || pare "o commit $SHA não tem a pasta api/ (é anterior à nova stack)."

etapa "API: dependências"
cd "$API"
"$COMPOSER" install --no-dev --optimize-autoloader --no-interaction --no-progress

etapa "API: .env e banco do desenvolvimento"
if [ ! -f .env ]; then
  cp .env.example .env
  NOVO_ENV=1
fi
# Aplica ENV_DEV sobre o .env (substitui a linha da chave ou acrescenta no fim).
while IFS= read -r linha; do
  chave="${linha%%=*}"
  awk -v k="$chave" -v l="$linha" \
    '!feito && $0 ~ ("^#? *" k "=") { print l; feito=1; next } { print } END { if (!feito) print l }' \
    .env > .env.tmp
  mv .env.tmp .env
done <<< "$ENV_DEV"
chmod 640 .env
[ "${NOVO_ENV:-0}" = 1 ] && php artisan key:generate --force
mkdir -p "$(dirname "$BANCO")"
[ -f "$BANCO" ] || touch "$BANCO"
permissoes

etapa "API: migrations e caches"
php artisan optimize:clear
php artisan migrate --force
php artisan config:cache
php artisan route:cache
permissoes

etapa "Front: pacote compilado no mesmo commit"
TMP="$DIR/web/out.novo"
rm -rf "$TMP"; mkdir -p "$TMP"
tar -xzf "$PACOTE" -C "$TMP"
[ "$(tr -d '[:space:]' < "$TMP/REVISAO.txt" 2>/dev/null)" = "$SHA" ] || { rm -rf "$TMP"; pare "o pacote do front não é do commit $SHA."; }
[ -f "$TMP/index.html" ] || { rm -rf "$TMP"; pare "o pacote do front não tem index.html."; }
rm -rf "$DIR/web/out.velho"
[ -d "$DIR/web/out" ] && mv "$DIR/web/out" "$DIR/web/out.velho"
mv "$TMP" "$DIR/web/out"
rm -rf "$DIR/web/out.velho" "$PACOTE"

etapa "Conferência"
falhou=0
confere() { r="$(http "$URL$1")"; printf '  %-24s %s (esperado %s)\n' "$1" "$r" "$2"; [ "$r" = "$2" ] || falhou=1; }
confere /novo/ 200
confere /api/v1/health 200
confere /api/v1/auth/me 401
confere /api/.env 404

printf '%s  %s  %s -> %s  %s\n' "$(date '+%F %T')" "$REF" "${ANTES:0:7}" "${SHA:0:7}" \
  "$([ $falhou = 0 ] && echo ok || echo FALHOU)" >> "$HOME/deploy-dev.log"
[ $falhou = 0 ] || pare "o ambiente subiu, mas a conferência falhou. Veja: sudo tail /var/log/apache2/intranet-dev-error.log e $API/storage/logs/"
echo
echo "Desenvolvimento em $URL/novo/ com $REF ($SHA)."
