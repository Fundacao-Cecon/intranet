# Ambientes e processo de desenvolvimento

Como uma mudança sai do computador de quem desenvolve, passa pelo ambiente de testes na VM e chega à produção. Este guia é para quem desenvolve e para quem administra a VM.

- Por que é assim: [ADR 0009](decisoes/0009-ambientes-na-vm.md).
- Branches e PRs: [git-flow.md](git-flow.md).
- Convivência do legado com a nova stack e a troca do `/`: [transicao.md](transicao.md).

## Resumo

| Ambiente | Onde | Endereço | Versão | Banco |
|---|---|---|---|---|
| **Local** | o seu computador | `http://localhost:8080/novo/` (`npm run dev:proxy`) | o que você está editando | SQLite descartável |
| **Desenvolvimento (testes)** | VM, `/var/www/html/Intranet-dev` | `http://192.168.30.8:8080/novo/` | uma branch, tag ou commit do GitHub (em geral `develop`) | `api/storage/app/intranet-dev.sqlite`, só dados de teste |
| **Produção** | VM, `/var/www/html/Intranet` | `http://192.168.30.8/Intranet/` | a versão estável: hoje o legado; depois da 1.0.0, uma tag de `main` | `database.db` real |

```mermaid
flowchart LR
    L[Local<br/>feature/Txxx] -->|push + PR| G[GitHub<br/>CI verde]
    G -->|deploy-dev.ps1 -Ref feature/...| D[Desenvolvimento<br/>VM :8080]
    D -->|teste no navegador ok| M[merge em develop]
    M -->|deploy-dev.ps1| D
    M -->|release/X.Y.Z + tag em main| P[Produção<br/>VM :80]
```

## Regras

1. **O desenvolvimento só recebe o que está no GitHub.** Não edite arquivos em `Intranet-dev` pela VM (nem pelo VS Code remoto): o próximo deploy volta a pasta ao commit pedido e apaga a mudança. Corrija no seu computador, faça push e publique de novo.
2. **A produção só recebe releases.** Nada de `git pull`, cópia de arquivo ou edição em `/var/www/html/Intranet`. Hoje ela roda o legado congelado ([ADR 0008](decisoes/0008-laravel-e-nextjs-em-fatias.md)); a troca para a nova stack segue o runbook da [transicao.md](transicao.md#5-runbook--troca-do--100).
3. **Cada ambiente tem o próprio banco.** Nunca copie o `database.db` da produção para o desenvolvimento: ele guarda hashes de senha reais.
4. **Uma pessoa testa por vez** no desenvolvimento. Antes de publicar, avise no grupo da equipe; o último deploy vence.
5. **Snapshot no Proxmox antes de mexer no sistema** (atualizar pacotes, Apache ou PHP), porque desenvolvimento e produção dividem a mesma VM.

## Dia a dia

### 1. Desenvolver no seu computador

```powershell
git switch develop
git pull
git switch -c feature/T025-login-sem-caixa
```

Teste primeiro, depois o código. Antes do PR, rode o que o CI roda:

```powershell
cd api; php artisan test; vendor/bin/pint --test; vendor/bin/phpstan analyse; cd ..
```

```powershell
cd web; npm test -- --run; npm run lint; npm run typecheck; npm run build; cd ..
```

Para ver no navegador localmente: `php artisan serve` em `api/` e `npm run dev:proxy` em `web/`, e abra `http://localhost:8080/novo/`.

### 2. Abrir o PR

```powershell
git push
```

Abra o PR para `develop` e espere o CI ficar verde ([git-flow.md](git-flow.md)).

### 3. Testar o PR no ambiente de desenvolvimento

Na raiz do repositório, no seu computador:

```powershell
.\deploy\vm\deploy-dev.ps1 -Ref feature/T025-login-sem-caixa
```

O script:

1. confere que o commit está no GitHub;
2. compila o `web/` naquele commit, numa pasta temporária;
3. envia o pacote para a VM e roda `deploy/vm/deploy-dev.sh` lá, que:
   - faz checkout do mesmo commit em `Intranet-dev`;
   - roda `composer install`, as migrations e os caches;
   - troca o front;
   - confere `/novo/` (200), `/api/v1/health` (200) e `/api/v1/auth/me` (401).

Leva de 1 a 3 minutos. Se a conferência falhar, ele para e mostra onde olhar.

Abra `http://192.168.30.8:8080/novo/` e siga o roteiro manual da tarefa. Para ver qual commit está no ar, abra `http://192.168.30.8:8080/novo/REVISAO.txt`. O histórico dos deploys fica em `~/deploy-dev.log`, na VM.

### 4. Depois do merge

Publique `develop` de novo, para o ambiente de testes refletir o que foi aceito:

```powershell
.\deploy\vm\deploy-dev.ps1
```

### 5. Release para a produção

Segue o [git-flow.md](git-flow.md):

1. `release/X.Y.Z` a partir de `develop`;
2. testar `-Ref release/X.Y.Z` no desenvolvimento;
3. merge em `main` e tag `vX.Y.Z`.

A implantação na produção da nova stack ainda não existe: ela entra na Fase 4 (T070, T077 e T082), com HTTPS e uma ADR própria. Até lá, a produção é o legado.

## Usuário de teste no desenvolvimento

O banco do desenvolvimento nasce vazio. Quem administra a VM cria um usuário de teste. Escolha a senha na hora: ela não fica no histórico do shell, porque é digitada no prompt.

```bash
cd /var/www/html/Intranet-dev/api
php artisan tinker --execute '
$u = trim(readline("Usuário: ")); $s = trim(readline("Senha (10+ caracteres): "));
DB::table("users")->insert(["username" => $u, "password" => password_hash($s, PASSWORD_BCRYPT), "role" => "admin", "created_at" => now()]);
echo "criado\n";'
```

Quando existir `php artisan intranet:create-user` (T063), use-o no lugar deste comando.

## Primeira configuração da VM (uma vez)

Feito por quem administra a VM, com a senha do `sudo`.

1. **Snapshot** da VM no Proxmox.
2. Copie a pasta `deploy/vm` para a VM e rode a otimização. No seu computador:

   ```powershell
   scp -r -i $env:USERPROFILE\.ssh\id_intranet deploy\vm fceconti@192.168.30.8:deploy-vm
   ```

   ```powershell
   ssh -t -i $env:USERPROFILE\.ssh\id_intranet fceconti@192.168.30.8 "bash ~/deploy-vm/otimizar-vm.sh"
   ```

   O `otimizar-vm.sh` faz, nesta ordem (cada remoção ou instalação mostra a lista e pede `S`):

   | Etapa | O que faz |
   |---|---|
   | 1 | Ativa o repositório `trixie-security` |
   | 2 | Atualiza o sistema (`full-upgrade`); o site pode piscar por alguns segundos |
   | 3 | Liga as atualizações automáticas de segurança e o firewall `ufw` (só 22, 80 e 8080) |
   | 4 | Remove o ambiente gráfico e os serviços de desktop, depois de simular e **parar se algum pacote essencial** (sudo, SSH, rede, Apache, PHP, Git) estiver na lista |
   | 5 | Instala as proteções do Apache (`intranet-protecao.conf`) e o site `intranet-dev.conf` na porta 8080; roda `configtest` antes do `reload` e desfaz se falhar |
   | 6 | Apaga as versões antigas do VS Code remoto (mantém a mais nova) |
   | 7 | Confere: a produção responde 200, e banco, `.git` e `Intranet-dev` pela porta 80 respondem 403 |

3. Se o script avisar, reinicie numa hora de pouco uso: `sudo reboot`.
4. Prepare a pasta de testes. Ela vira um clone do repositório, e o conteúdo antigo vai para `~/arquivo/Intranet-dev-legado-2026-10/`, sem apagar nada:

   ```powershell
   ssh -i $env:USERPROFILE\.ssh\id_intranet fceconti@192.168.30.8 "bash ~/deploy-vm/preparar-intranet-dev.sh"
   ```

5. Primeiro deploy: `.\deploy\vm\deploy-dev.ps1`, e crie o usuário de teste.

## Quando algo dá errado

| Sintoma | O que olhar | Como resolver |
|---|---|---|
| `deploy-dev.ps1`: "não está em nenhuma branch do GitHub" | Você não fez push | `git push` e rode de novo |
| `/novo/` abre, mas o login dá erro 500 | `sudo tail /var/log/apache2/intranet-dev-error.log` e `api/storage/logs/` na VM | Corrija no código, faça push e publique de novo |
| Erro 419 no login | O endereço do navegador não é `192.168.30.8:8080` (o Sanctum só aceita esse) | Acesse pelo IP e porta exatos, ou ajuste `SANCTUM_STATEFUL_DOMAINS` no `deploy-dev.sh` |
| "Permission denied" em `storage/` | Dono ou grupo errados | Rodar o deploy de novo (ele refaz as permissões) |
| A porta 8080 não abre de outro computador | `sudo ufw status` na VM | A regra 8080/tcp deve aparecer como ALLOW |
| A produção parou depois de mexer no Apache | `sudo apache2ctl configtest` | `sudo a2disconf intranet-protecao` ou `sudo a2dissite intranet-dev`, depois `sudo systemctl reload apache2`; em último caso, volte o snapshot |
| Quero voltar o desenvolvimento para a versão anterior | `~/deploy-dev.log` na VM mostra o commit anterior | `.\deploy\vm\deploy-dev.ps1 -Ref <sha anterior>` |

**Para recuperar o conteúdo antigo de `Intranet-dev`:**
- os arquivos estão em `~/arquivo/Intranet-dev-legado-2026-10/`;
- o commit `c64886d` pode ser recuperado com `git clone ~/arquivo/Intranet-dev-legado-2026-10/intranet-dev.bundle`.

## Arquivos

| Arquivo | Para que serve | Onde roda |
|---|---|---|
| [`deploy/vm/deploy-dev.ps1`](../deploy/vm/deploy-dev.ps1) | Publica um commit no desenvolvimento | No seu computador (PowerShell) |
| [`deploy/vm/deploy-dev.sh`](../deploy/vm/deploy-dev.sh) | Parte do deploy que roda na VM, sem senha | Na VM, chamado pelo `.ps1` |
| [`deploy/vm/otimizar-vm.sh`](../deploy/vm/otimizar-vm.sh) | Configuração inicial e dedicação da VM | Na VM, uma vez, com `sudo` |
| [`deploy/vm/preparar-intranet-dev.sh`](../deploy/vm/preparar-intranet-dev.sh) | Arquiva o conteúdo antigo e clona o repositório em `Intranet-dev` | Na VM, uma vez |
| [`deploy/vm/apache/intranet-dev.conf`](../deploy/vm/apache/intranet-dev.conf) | Site da porta 8080 | `/etc/apache2/sites-available/` |
| [`deploy/vm/apache/intranet-protecao.conf`](../deploy/vm/apache/intranet-protecao.conf) | Proteções para todos os sites | `/etc/apache2/conf-available/` |

## Acesso à VM

- **SSH:** `fceconti@192.168.30.8`, com chave (`id_intranet`). O `sudo` pede senha, exceto para gerenciar o Apache, ler os logs dele e usar `chown`/`chmod` em `/var/www/html` (`/etc/sudoers.d/fceconti-intranet`).
- **Console:** pelo Proxmox. Depois da otimização é só texto; não há mais ambiente gráfico.
- **VS Code remoto:** continua funcionando para ler logs e investigar, mas não para editar `Intranet-dev` (regra 1).
