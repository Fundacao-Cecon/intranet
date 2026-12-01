# ADR 0009 — Ambientes na VM: Intranet-dev para testes, Intranet para produção

**Status:** aceita
**Data:** 2026-12-01
**Quem decidiu:** a pessoa que mantém o projeto (Vinny1313)
**Relaciona-se com:** [ADR 0008](0008-laravel-e-nextjs-em-fatias.md) (Laravel + Next em fatias), [transicao.md](../transicao.md) (convivência e troca), [ambientes.md](../ambientes.md) (como usar no dia a dia)

## Contexto

A Intranet roda numa única VM Debian 13 no Proxmox (`intranet-server`, 192.168.30.8): 4 vCPU, 5,8 GB de RAM e 94 GB de disco. O Apache 2.4 usa `mod_php` 8.4. Em 01/12/2026 havia três coisas em `/var/www/html`, todas servidas pela porta 80:

| Pasta | O que era |
|---|---|
| `Intranet/` | **Produção**: o `index.php` monolítico (legado), com `database.db` e `uploads/` reais |
| `Intranet-dev/` | Cópia de testes do legado, com 1 commit nunca enviado ao GitHub (`c64886d`) e arquivos fora do git, inclusive `intranet_dump.sql` |
| `Intranet-nova/` | Pasta vazia, criada para a nova stack na porta 8080 |

Problemas encontrados no levantamento:

1. **Arquivos sensíveis expostos pela porta 80:** `Intranet/database.db`, `Intranet/.git/`, `Intranet-dev/intranet_dump.sql`, `Intranet-dev/.git/` e `/database.db` na raiz respondiam 200.
2. **Os `.htaccess` das pastas `uploads/` não valem**, porque o Apache está com `AllowOverride None`. Um `.php` enviado para `uploads/` seria executado.
3. **Sem atualização de segurança:** faltava o repositório `trixie-security`, havia 356 pacotes desatualizados e a máquina estava ligada havia 273 dias.
4. **VM com desktop completo** (GNOME, Firefox, LibreOffice, impressão, Bluetooth) sem uso num servidor.
5. Não havia um lugar definido para testar uma versão em desenvolvimento antes de ela chegar à produção.

Restrições:
- a produção não pode parar;
- não há Node em produção (ADR 0008);
- só há esta VM;
- o usuário `fceconti` tem `sudo` sem senha apenas para gerenciar o Apache e para `chown`/`chmod` em `/var/www/html`;
- o resto precisa da senha de quem administra a VM.

## Decisão

1. **Dois ambientes na mesma VM, com papéis fixos:**

   | Ambiente | Pasta | Endereço | O que roda | Quem muda |
   |---|---|---|---|---|
   | **Desenvolvimento (testes)** | `/var/www/html/Intranet-dev` | `http://192.168.30.8:8080/novo/` | Qualquer branch ou commit do GitHub, em geral `develop` | O script `deploy/vm/deploy-dev.ps1`, nunca à mão |
   | **Produção** | `/var/www/html/Intranet` | `http://192.168.30.8/Intranet/` | Só a versão estável: hoje o legado; depois da troca, uma tag `vX.Y.Z` de `main` | Só por release (Fase 4 do roadmap), com backup antes |

2. **`Intranet-dev` passa a ser um clone do repositório**, sem edição manual. O que for testado lá tem de existir no GitHub. O conteúdo antigo da pasta foi arquivado (veja o item 8).

3. **Portas separadas, um site do Apache por ambiente.** A produção continua na porta 80, sem nenhuma mudança no `000-default.conf`. O desenvolvimento usa o site `intranet-dev.conf` na porta 8080, com o mesmo desenho que a produção terá no futuro (mesma origem):

   ```text
   :8080  /            → redireciona para /novo/
          /novo/…      → Intranet-dev/web/out        (Next exportado, estático)
          /api/…       → Intranet-dev/api/public/index.php (Laravel)
          /sanctum/…   → Intranet-dev/api/public/index.php
          o resto      → 403
   ```

   A pasta inteira `Intranet-dev` fica bloqueada para **todos** os sites. Assim a porta 80 não entrega o código, o `.env` nem o banco de teste.

4. **Banco próprio por ambiente.**
   - O desenvolvimento usa `Intranet-dev/api/storage/app/intranet-dev.sqlite`, criado pelas migrations, só com dados de teste.
   - **Nunca** apontar o desenvolvimento para o `database.db` da produção, nem copiar esse banco para lá: ele tem hashes de senha reais.

5. **Front compilado fora da VM.**
   - O `deploy-dev.ps1` compila o `web/` neste computador, a partir do commit exato que vai para a VM, e envia o resultado por `scp`.
   - A VM continua sem Node, como a produção.
   - O script confere que o front e a API vieram do mesmo commit.

6. **Proteções do Apache para todos os sites** (`intranet-protecao.conf`):
   - negar `.git`, arquivos que começam com ponto, `.db`, `.sqlite`, `.sql`, `.bak` e `.env`;
   - desligar a listagem de pastas;
   - não executar PHP dentro de nenhuma pasta `uploads/`;
   - `ServerTokens Prod` e `ServerSignature Off`.

   Os downloads da produção não são afetados, porque passam pelo `readfile()` do `index.php`, e não por links diretos.

7. **VM dedicada:**
   - remover o ambiente gráfico e os serviços de desktop;
   - ativar o repositório de segurança e as atualizações automáticas de segurança;
   - liberar no firewall (`ufw`) só as portas 22, 80 e 8080.

   O VS Code remoto, o Git, o Composer e o SQLite continuam disponíveis para desenvolver na VM.

8. **Nada é apagado na reorganização.** O conteúdo antigo de `Intranet-dev` vai para `~/arquivo/Intranet-dev-legado-2026-10/`, com um `git bundle` que guarda o commit `c64886d`. O mesmo vale para os arquivos `.bak` da configuração.

## Opções consideradas

### A. Pasta nova `Intranet-nova` para a nova stack (plano anterior)
| Dimensão | Avaliação |
|---|---|
| Complexidade | Baixa |
| Custo | Nenhum |
| Clareza | Ruim: três pastas, e não fica claro qual é a de testes |
| Segurança | Igual à C, se a pasta for bloqueada |

**Prós:** não mexe no `Intranet-dev` antigo.
**Contras:** contraria o combinado da equipe de que `Intranet-dev` é a pasta de testes; deixa uma cópia velha e exposta do legado.

### B. Uma segunda VM só para desenvolvimento
| Dimensão | Avaliação |
|---|---|
| Complexidade | Média: nova VM, novo IP, outra configuração |
| Custo | Mais RAM e disco no Proxmox, e mais uma máquina para atualizar |
| Isolamento | O melhor: um erro no desenvolvimento não chega perto da produção |

**Prós:** isolamento total.
**Contras:** dobra a manutenção para uma equipe de uma ou duas pessoas. A VM atual usa cerca de 600 MB de RAM, então sobra capacidade.

### C. `Intranet-dev` como clone do repositório, porta 8080, banco próprio (escolhida)
| Dimensão | Avaliação |
|---|---|
| Complexidade | Baixa: um site do Apache e um script de deploy |
| Custo | Nenhum |
| Isolamento | Bom: pasta, porta, banco, cookie e logs próprios; mesma máquina e mesmo PHP |
| Clareza | Alta: nome da pasta = papel |

**Prós:** usa a pasta que a equipe já conhece; testa o mesmo desenho de mesma origem que a produção terá; deploy repetível.
**Contras:** desenvolvimento e produção dividem PHP, Apache e disco. Uma atualização do PHP, ou um erro de configuração do Apache, afeta os dois.

### D. Desenvolvimento com Node na VM (`next dev` ou build local na VM)
**Prós:** dá para compilar tudo dentro da VM.
**Contras:** instala Node e as dependências de desenvolvimento num servidor, e a versão do Debian (20) é diferente da do CI (24). **Adiado:** reavaliar se a equipe passar a desenvolver só pela VM.

## Análise das trocas

A troca principal é **isolamento contra manutenção**. A opção B isola melhor, mas o risco que ela evita (o desenvolvimento afetar a produção) é pequeno se três coisas forem respeitadas:
- o desenvolvimento nunca escreve no banco nem nas pastas da produção;
- o Apache recusa servir uma pasta pela porta errada;
- toda mudança de Apache passa por `apache2ctl configtest` antes do `reload`.

O risco que sobra, o PHP compartilhado, já existe hoje e se resolve com o snapshot do Proxmox antes de cada atualização.

## Consequências

- **Fica mais fácil:**
  - testar um PR na VM antes do merge (`deploy-dev.ps1 -Ref feature/...`);
  - mostrar a versão nova para outras pessoas pela rede;
  - ensaiar no desenvolvimento a configuração que a produção vai usar na Fase 4.
- **Fica mais difícil:** editar direto na VM. Quem fizer isso terá a mudança desfeita no próximo deploy, porque o script restaura a pasta ao commit pedido.
- **Fica proibido:** copiar o `database.db` da produção para o desenvolvimento, e servir o desenvolvimento pela porta 80.
- **Revisitar:**
  - quando a produção migrar para a nova stack (T070 e T082): HTTPS, `php-fpm` e um site próprio para a produção;
  - se surgir uma segunda pessoa testando ao mesmo tempo (uma pasta e um banco por pessoa, ou a opção B);
  - se a equipe quiser compilar o front na VM (opção D).

## Itens de ação

1. [x] Registrar esta decisão e o guia [ambientes.md](../ambientes.md).
2. [ ] Snapshot da VM no Proxmox (quem administra a VM).
3. [ ] Rodar `deploy/vm/otimizar-vm.sh` na VM, com `sudo`: segurança, limpeza, firewall e Apache.
4. [ ] Arquivar o conteúdo antigo de `Intranet-dev` e clonar o repositório (`deploy/vm/preparar-intranet-dev.sh`).
5. [ ] Primeiro deploy: `deploy/vm/deploy-dev.ps1 -Ref develop`, e conferir `/novo/` e `/api/v1/health`.
6. [ ] Criar o usuário de teste do ambiente de desenvolvimento (quem administra, pelo `artisan`).
7. [ ] Na Fase 4, escrever a ADR da produção na nova stack (HTTPS e `php-fpm`).
