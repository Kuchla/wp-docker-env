# WordPress local com Docker

Versão 1.0

Ambiente para desenvolvimento local, com Nginx, PHP-FPM, MariaDB e WP-CLI. Não use em servidor.

## Instalar

Precisa de Linux ou WSL2, com Git, Docker e Docker Compose.

```bash
mkdir -p ~/projects && cd ~/projects
git clone https://github.com/SEU_USUARIO/wp-docker-env.git meu-site
cd meu-site
./site install
```

Site: http://localhost. Painel: http://localhost/wp-admin (usuário `admin`, senha `admin`).

O `./site install` cria o `.env` na primeira vez. Para mudar algo antes (versão, título, senha), rode `cp .env.example .env` e edite. Valores com espaço precisam de aspas: `WP_TITLE="Meu Site"`.

Se a porta 80 ou 3306 estiver em uso, desligue o outro programa ou mude `HTTP_PORT`, `DB_PORT` e `WP_URL` no `.env` antes de instalar.

## Uso diário

```bash
./site start    # liga este site e desliga o outro
./site stop     # desliga; o conteúdo é mantido
```

Fica ligado **um site por vez**, e todos usam as mesmas portas. Os sites não ligam sozinhos quando o computador reinicia.

**Para não perder o acesso ao conteúdo:**

* nunca use `docker compose down -v`: o `-v` apaga o banco;
* cada site fica em uma pasta com nome diferente, e a pasta **não pode ser renomeada** depois de instalar: o site abriria com um banco vazio.

**Bom saber:**

* Todos os sites abrem em `http://localhost`. Se o navegador misturar login ou cache, use uma janela anônima ou um perfil para cada site.
* Os erros do PHP e do WordPress ficam em `wordpress/wp-content/debug.log`.
* E-mails não são enviados. Exceção: um plugin de SMTP já configurado, comum em bancos importados, **envia de verdade**. Desative-o.

## Comandos

Rode `./site` sem nada para ver esta lista no terminal.

| Comando | O que faz |
| --- | --- |
| `./site install` | Instala o site; também aplica uma atualização do ambiente |
| `./site start` | Liga este site e desliga o outro |
| `./site stop` | Desliga, mantendo o conteúdo |
| `./site info` | Mostra versões, tema e subsites |
| `./site logs nginx` | Mostra os logs (sem nome, mostra todos) |
| `./site wp-version 6.9` | Troca a versão do WordPress |
| `./site php 8.4` | Troca a versão do PHP (de 7.4 a 8.5) |
| `./site multisite on` / `off` | Liga ou desliga o Multisite |
| `./site new loja "Loja"` | Cria um subsite |
| `./site copy main loja` | Copia um site inteiro para um subsite novo |
| `./site backup` | Salva o banco e as imagens |
| `./site restore backups/x.tar.gz` | Restaura um backup |
| `./site import database/x.sql` | Importa outro site e ajusta os endereços |
| `./site wp plugin list` | Roda qualquer comando do WP-CLI |
| `./site xdebug on` / `off` | Liga ou desliga o Xdebug, que vem desligado |
| `./site shell` / `./site shell db` | Abre o terminal do PHP ou do banco |
| `./site reset` | **Apaga o banco e o core** para recomeçar do zero; pede confirmação e mantém `wp-content` |

## Um repositório por site

Cada site pode ter o próprio repositório, criado a partir deste:

1. No GitHub, abra este repositório, clique em **Use this template** e em **Create a new repository**. Dê o nome do site. Se o botão não aparecer, marque **Template repository** em **Settings**.
2. No seu computador:

```bash
cd ~/projects
git clone https://github.com/SEU_USUARIO/meu-site.git
cd meu-site
./site install
```

3. Libere no Git os temas e plugins feitos por você, como explicado abaixo, e faça o commit.

**Se você já instalou pelo clone direto**, não precisa refazer: crie no GitHub um repositório vazio com o nome do site e, na pasta do site, troque o endereço:

```bash
git remote set-url origin https://github.com/SEU_USUARIO/meu-site.git
git push -u origin main
```

## Git: só o que você fez

Por padrão, plugins e temas **não** vão para o Git. Libere os seus, um por linha, nestes dois arquivos, criados pelo `./site install`:

* `wordpress/wp-content/plugins/.gitignore`
* `wordpress/wp-content/themes/.gitignore`

```gitignore
!/meu-plugin/
!/plugin-de-um-arquivo.php
```

Vão sempre para o Git: `mu-plugins` e os arquivos desta estrutura. Ficam sempre fora: core, `.env`, uploads, backups e dumps.

Plugins e temas de terceiros não ficam no Git nem no `./site backup`. Guarde a lista deles, com as versões, e faça o commit. Rode de novo quando instalar ou atualizar algum:

```bash
./site wp plugin list --fields=name,status,version > plugins.txt
./site wp theme list --fields=name,status,version > themes.txt
```

Se um plugin de terceiros já estava no Git, tire-o assim (os arquivos continuam no disco):

```bash
git rm -r --cached wordpress/wp-content/plugins/nome-do-plugin
```

## Trocar a versão do WordPress

Serve para subir e para descer:

```bash
./site wp-version 6.9
./site wp-version latest
```

O comando faz backup do banco antes. A versão fica parada até você trocar de novo. Pelo painel também funciona, mas sem backup.

A versão em uso fica no `.env`, que não vai para o Git. Para fixar outra versão no repositório, mude `WORDPRESS_VERSION` no `.env.example` e faça o commit: ela vale para as próximas instalações a partir do Git.

Posts, páginas, usuários, senhas, opções, uploads, temas, plugins e subsites são mantidos. Fique atento a:

* **temas e plugins novos em versões antigas:** podem dar erro. O comando avisa e mostra o que fazer; sempre dá para subir de volta;
* **edição em versão antiga:** o editor antigo pode não reconhecer blocos novos. Abrir não muda nada, mas salvar ou "recuperar" o bloco pode alterar aquele conteúdo;
* **arquivos do core:** o que você mudar em `wp-admin` ou `wp-includes` é substituído. Use temas, plugins ou `mu-plugins`.

## Multisite

Pode ir e voltar quantas vezes quiser, sem perder conteúdo:

```bash
./site multisite on       # vira Multisite
./site new loja "Loja"    # cria http://localhost/loja/
./site multisite off      # volta a site único
```

Em site único, os subsites não abrem, mas ficam guardados no banco e voltam ao religar o Multisite. O Multisite precisa da porta 80.

Para subdomínios (`http://loja.localhost`), use `MULTISITE_SUBDOMAINS=true` no `.env` antes de ligar pela primeira vez.

### Copiar um site para um subsite novo

```bash
./site copy main loja "Loja"     # copia o site principal
./site copy loja loja-teste      # copia um subsite
```

Leva conteúdo, configurações, tema e plugins ativos, imagens e permissões dos usuários, e ajusta os endereços. A origem não muda. Se o destino já existir, o comando para sem alterar nada.

Links escritos sem o endereço completo (`/contato/`) continuam apontando para o site principal. Plugins que guardam dados em arquivos próprios podem precisar de ajuste na cópia.

## Backup

```bash
./site backup                            # salva o banco e as imagens em backups/
./site restore backups/arquivo.tar.gz    # restaura os dois
```

O backup leva o banco inteiro e a pasta `uploads`, com os subsites incluídos. Temas e plugins ficam de fora: guarde os seus no Git e reinstale os de terceiros. Copie os backups importantes para fora do computador, porque eles não vão para o Git.

Ao restaurar:

* o banco volta **inteiro** ao que era no dia do backup, e o Multisite volta ligado ou desligado, como estava. O que foi criado depois sai do site, mas fica no backup automático;
* **nenhuma imagem é apagada**. As enviadas depois do backup continuam na pasta, mas saem da Biblioteca de Mídia, porque a lista dela fica no banco;
* uma imagem de mesmo nome volta à versão do backup;
* backups antigos, só com o banco (`.sql`), continuam funcionando.

Os comandos também fazem um backup automático (`backups/before-...`) antes de trocar a versão, importar, restaurar, copiar, resetar ou mudar o Multisite. Ele leva as imagens só quando o comando pode mexer nelas. Fica **só o último automático** de cada site. Os que você faz com `./site backup` nunca são apagados: apague os que não precisar, porque com muitas imagens eles ficam grandes.

## Importar outro site

Copie o arquivo (`.sql`, `.sql.gz` ou `.tar.gz` do `./site backup`) para `database/`:

```bash
./site import database/arquivo.sql
```

O conteúdo atual deste site é substituído, com backup automático antes. O arquivo é testado primeiro em um banco temporário: se estiver cortado, tiver erro ou mexer em outro banco, é recusado e **o site não muda**. Se algo falhar depois disso, o site volta sozinho ao estado anterior. O `./site restore` tem a mesma proteção.

Os endereços são trocados em todo o conteúdo, inclusive de redes Multisite em subpasta ou subdomínio. E-mails e endereços parecidos não são alterados. O `.sql` não traz imagens: copie a pasta `uploads` do site para `wordpress/wp-content/`. Só importe arquivos de origem conhecida, porque o conteúdo deles passa a valer no seu site.

Não são aceitos arquivos com mais de um banco, com mais de uma rede ou com uma rede em que o site principal não é o número 1.

## Recuperar o site em outro computador

Você precisa do repositório do site no Git e de um arquivo do `./site backup`.

```bash
cd ~/projects
git clone https://github.com/SEU_USUARIO/meu-site.git
cd meu-site
./site install

# plugins e temas de terceiros, conforme plugins.txt e themes.txt
./site wp plugin install nome-do-plugin --version=1.2.3
./site wp theme install nome-do-tema --version=1.2.3

# por último, o conteúdo
cp /caminho/wordpress-DATA.tar.gz database/
./site import database/wordpress-DATA.tar.gz
```

* Siga esta ordem: com os plugins já instalados, o import os deixa ativos como estavam.
* Plugins pagos não são baixados pelo nome: copie a pasta deles para `wordpress/wp-content/plugins/`.
* O import traz banco, imagens e Multisite. O login volta a ser o do site original.
* Se o site usava outra versão do WordPress, rode `./site wp-version` com ela antes do import.

## Atualizar um site já instalado

Quando este ambiente mudar, faça antes o commit do que estiver pendente no site. Depois, na pasta do site:

```bash
./site stop
git fetch https://github.com/SEU_USUARIO/wp-docker-env.git main
git checkout FETCH_HEAD -- . ':!wordpress' ':!.env.example'
./site install
git commit -m "Atualiza o ambiente"
```

Use estes comandos no lugar do `git pull`: o repositório do site não compartilha o histórico com este. Se o site ainda não usa Git, rode `git init` na pasta antes.

Não mudam: banco, a pasta `wordpress` inteira (uploads, temas, plugins e as listas do Git), o `.env` e o `.env.example`. Os outros arquivos do ambiente são substituídos, inclusive este README e o `.gitignore` da pasta principal. Para ver o que mudou antes do commit: `git diff --cached`.

## Outras informações

* **Banco por um programa do Windows** (DBeaver, por exemplo): servidor `localhost`, porta `3306`, usuário e senha `wordpress`.
* **Xdebug no VS Code:** rode `./site xdebug on`, abra a pasta pelo WSL, instale a extensão PHP Debug e aperte `F5`. Em outro editor, use a porta `9003` e ligue `/var/www/html` à pasta `wordpress`.
* **Dois sites ligados juntos:** em um deles, mude `HTTP_PORT`, `DB_PORT` e `WP_URL` no `.env`, rode `./site start` e depois `./site wp search-replace http://localhost http://localhost:8080 --skip-columns=guid`.
* **Imagem do PHP:** é uma só para todos os sites com a mesma versão do PHP.
* **Logs dos containers:** no máximo 30 MB cada. Veja com `./site logs`.