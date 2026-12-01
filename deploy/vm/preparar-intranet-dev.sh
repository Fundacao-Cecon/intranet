#!/bin/bash
# Transforma /var/www/html/Intranet-dev num clone do repositório (uma vez só).
# Decisão: docs/decisoes/0009-ambientes-na-vm.md. Guia: docs/ambientes.md.
#
# NÃO apaga nada: o conteúdo antigo vai para ~/arquivo/Intranet-dev-legado-2026-10/, com um
# git bundle de todas as branches (inclui o commit c64886d, que nunca foi enviado ao GitHub).
# Roda como fceconti, sem sudo:   bash preparar-intranet-dev.sh
set -euo pipefail

DIR=/var/www/html/Intranet-dev
ARQ="$HOME/arquivo/Intranet-dev-legado-2026-10"
REPO=https://github.com/Fundacao-Cecon/intranet.git
pare() { printf '\nPARADO: %s\n' "$*" >&2; exit 1; }

[ "$(id -un)" = fceconti ] || pare "rode como fceconti."
[ -d "$DIR" ] || pare "$DIR não existe."
[ -w "$DIR" ] || pare "sem permissão de escrita em $DIR."
if git -C "$DIR" remote get-url origin 2>/dev/null | grep -q 'Fundacao-Cecon/intranet' \
   && [ -d "$DIR/api" ]; then
  echo "$DIR já é um clone da nova stack; nada a fazer."; exit 0
fi
[ -e "$ARQ" ] && pare "$ARQ já existe; confira antes de continuar."

echo "== Arquivando o conteúdo antigo em $ARQ"
mkdir -p "$ARQ"
if [ -d "$DIR/.git" ]; then
  git -C "$DIR" bundle create "$ARQ/intranet-dev.bundle" --all
  git -C "$DIR" bundle verify "$ARQ/intranet-dev.bundle" >/dev/null
  { git -C "$DIR" log --oneline --all -10; echo; git -C "$DIR" status --short; } > "$ARQ/estado-do-git.txt"
fi
# Mesmo sistema de arquivos (/var e /home no mesmo disco): mover é instantâneo e não copia.
find "$DIR" -mindepth 1 -maxdepth 1 -exec mv -t "$ARQ" {} +
[ -z "$(ls -A "$DIR")" ] || pare "sobrou algo em $DIR; confira."
echo "   $(du -sh "$ARQ" | cut -f1) arquivados"

echo "== Clonando $REPO"
git clone --quiet "$REPO" "$DIR"
git -C "$DIR" config core.fileMode false
echo "   $(git -C "$DIR" log --oneline -1)"
echo
echo "Pronto. Próximo passo, no computador de desenvolvimento: deploy\\vm\\deploy-dev.ps1 -Ref develop"
