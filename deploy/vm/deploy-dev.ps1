<#
.SYNOPSIS
  Publica uma branch, tag ou commit do GitHub no ambiente de DESENVOLVIMENTO da VM
  (http://192.168.30.8:8080/novo/, pasta /var/www/html/Intranet-dev).

.DESCRIPTION
  1. Busca o commit no GitHub (o que vai para a VM tem de estar enviado: git push antes).
  2. Compila o front (web/) neste computador, naquele commit exato, numa pasta temporária.
  3. Envia o pacote por scp e roda deploy-dev.sh na VM, que faz checkout do mesmo commit,
     composer install, migrations e caches, troca o front e confere /novo/ e a API.

  A produção (/var/www/html/Intranet, porta 80) não é tocada.
  Decisão: docs/decisoes/0009-ambientes-na-vm.md. Guia: docs/ambientes.md.

.EXAMPLE
  .\deploy\vm\deploy-dev.ps1                                  # develop
.EXAMPLE
  .\deploy\vm\deploy-dev.ps1 -Ref feature/T025-login-sem-caixa
#>
param(
  [string]$Ref = 'develop',
  [string]$Servidor = 'fceconti@192.168.30.8',
  [string]$Chave = "$env:USERPROFILE\.ssh\id_intranet",
  # Só para ensaiar o deploy numa pasta e porta temporárias da VM; no uso normal, deixe vazio.
  [string]$EnsaioDir = '',
  [string]$EnsaioUrl = ''
)
$ErrorActionPreference = 'Stop'

function Invoke-Passo([string]$Titulo, [scriptblock]$Bloco) {
  Write-Host "`n== $Titulo" -ForegroundColor Cyan
  # Avisos que npm, git e ssh escrevem no stderr não são erro; quem decide é o código de saída.
  $ErrorActionPreference = 'Continue'
  $global:LASTEXITCODE = 0
  & $Bloco
  if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) { throw "Falhou: $Titulo (código $LASTEXITCODE)" }
}

$raiz = (git rev-parse --show-toplevel).Trim()
$scriptVm = Join-Path $raiz 'deploy\vm\deploy-dev.sh'
if (-not (Test-Path $Chave)) { throw "Chave SSH não encontrada: $Chave" }

Invoke-Passo "Buscando '$Ref' no GitHub" { git -C $raiz fetch --prune --tags origin }
$sha = $null
foreach ($candidato in @("origin/$Ref", "refs/tags/$Ref", $Ref)) {
  $sha = git -C $raiz rev-parse --verify --quiet "$candidato^{commit}"
  if ($LASTEXITCODE -eq 0 -and $sha) { break }
  $sha = $null
}
if (-not $sha) { throw "Não achei '$Ref' (branch no GitHub, tag ou commit)." }
$sha = $sha.Trim()
if (-not (git -C $raiz branch -r --contains $sha)) {
  throw "O commit $sha não está em nenhuma branch do GitHub. Faça push antes."
}
Write-Host "   commit $sha"

$tmp = Join-Path $env:TEMP "intranet-deploy-$($sha.Substring(0, 12))"
$pacote = Join-Path $env:TEMP "intranet-web-$($sha.Substring(0, 12)).tar.gz"
function Remove-PastaTemporaria {
  # cmd /c: no PowerShell 5.1, redirecionar o stderr de um programa vira erro e pararia o script.
  cmd /c "git -C `"$raiz`" worktree remove --force `"$tmp`" 2>nul"
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
  cmd /c "git -C `"$raiz`" worktree prune 2>nul"
}
try {
  Remove-PastaTemporaria
  Invoke-Passo 'Copiando o commit para uma pasta temporária' { git -C $raiz worktree add --detach --quiet $tmp $sha }
  if (-not (Test-Path (Join-Path $tmp 'web\package.json'))) { throw "O commit $sha não tem a pasta web/." }

  Push-Location (Join-Path $tmp 'web')
  try {
    Invoke-Passo 'Instalando as dependências do front (npm ci)' { npm ci --no-audit --no-fund }
    # O Next 16.4.3 interrompe o PRIMEIRO build de uma pasta nova para mostrar um aviso de
    # segurança (e pede para repetir). Por isso uma segunda tentativa; some ao atualizar o Next.
    Invoke-Passo 'Compilando o front (next build)' {
      npm run build
      if ($LASTEXITCODE -ne 0) { Write-Host '   repetindo o build uma vez'; npm run build }
    }
  } finally { Pop-Location }

  $out = Join-Path $tmp 'web\out'
  [IO.File]::WriteAllText((Join-Path $out 'REVISAO.txt'), "$sha`n")
  Invoke-Passo 'Empacotando' { tar -czf $pacote -C $out . }

  $remoto = "/home/fceconti/intranet-web-$($sha.Substring(0, 12)).tar.gz"
  Invoke-Passo 'Enviando o front para a VM' { scp -q -i $Chave -o BatchMode=yes $pacote "${Servidor}:$remoto" }
  # O script vai pela entrada padrão (cmd evita que o PowerShell altere fim de linha e codificação).
  $ensaio = ''
  if ($EnsaioDir) { $ensaio = "INTRANET_DEV_DIR=$EnsaioDir INTRANET_DEV_URL=$EnsaioUrl " }
  Invoke-Passo 'Publicando na VM' {
    cmd /c "ssh -i `"$Chave`" -o BatchMode=yes $Servidor ${ensaio}bash -s -- $sha $remoto $Ref < `"$scriptVm`""
  }
  Write-Host "`nPronto: http://192.168.30.8:8080/novo/ ($Ref, $($sha.Substring(0, 7)))" -ForegroundColor Green
} finally {
  Remove-PastaTemporaria
  if (Test-Path $pacote) { Remove-Item -Force $pacote }
}
