# Quitô

App web para dividir as despesas de uma viagem entre amigos ou família. Cada pessoa registra o que pagou e o app calcula o acerto final: quem paga quanto para quem.

Funciona no navegador de qualquer celular (Android e iPhone) e pode ser instalado na tela inicial. Cada pessoa entra com e-mail e senha e vê só as viagens de que participa. Para chamar a turma, quem está na viagem manda o link de convite.

## Como funciona

- **Viagens** com participantes e moeda própria.
- **Despesas** com quem pagou, categoria, data e entre quem dividir: igual, por cotas (ex.: casal = 2) ou valores exatos.
- **Acerto** com o saldo de cada um, a lista mínima de transferências e o botão "Marcar como pago".
- **Compartilhar** o link da viagem no grupo e **copiar resumo** para o WhatsApp.
- A lista "Suas viagens" fica guardada em cada aparelho; os dados ficam no Supabase.

## Configuração

1. Crie um projeto em [supabase.com](https://supabase.com).
2. No **SQL Editor**, rode o arquivo [`supabase.sql`](supabase.sql).
3. Em **Project Settings > API**, copie o Project URL e a chave *publishable* (ou *anon public*) para o arquivo [`config.js`](config.js).
4. Publique os arquivos em qualquer hospedagem estática (ex.: GitHub Pages).

As tabelas ficam fechadas para acesso direto. O app só conversa com o banco por funções que exigem login e que a pessoa participe da viagem.

### Segurança

- **Convite:** o link de convite (`#convite=...`) é diferente do código da viagem. Quem criou a viagem pode trocar o link (o antigo para de funcionar) e remover alguém.
- **Despesas:** cada despesa guarda quem lançou. Só essa pessoa ou quem criou a viagem pode editar ou apagar. A aba Pessoas mostra o histórico do que cada um fez.
- **Dados:** o banco confere cada despesa (valor, data, pessoas, divisão) antes de gravar.
- **Anti-robô (opcional):** crie um widget no Cloudflare Turnstile, cole a Site Key em `turnstileSiteKey` no `config.js` e a Secret Key no Supabase em Authentication > Bot and Abuse Protection.
- Ao atualizar um banco que já existe, rode só o arquivo [`supabase-atualizacao-4.sql`](supabase-atualizacao-4.sql).

## Arquivos

| Arquivo | O que é |
| --- | --- |
| `index.html` | O app inteiro (HTML, CSS e JavaScript, sem dependências) |
| `config.js` | Endereço e chave pública do Supabase, e o nome do app |
| `supabase.sql` | Tabelas e funções do banco de dados |
| `manifest.webmanifest`, `icon-*.png` | Ícone e dados para instalar na tela inicial |
