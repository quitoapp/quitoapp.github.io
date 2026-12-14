# Conta de Bordo

App web para dividir as despesas de uma viagem entre amigos ou família. Cada pessoa registra o que pagou e o app calcula o acerto final: quem paga quanto para quem.

Funciona no navegador de qualquer celular (Android e iPhone) e pode ser instalado na tela inicial. Não precisa de login: quem tem o link de uma viagem pode ver e registrar despesas nela.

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

As tabelas ficam fechadas para acesso direto. O app só conversa com o banco por funções que exigem o código (UUID) da viagem, então ninguém consegue listar as viagens dos outros.

## Arquivos

| Arquivo | O que é |
| --- | --- |
| `index.html` | O app inteiro (HTML, CSS e JavaScript, sem dependências) |
| `config.js` | Endereço e chave pública do Supabase, e o nome do app |
| `supabase.sql` | Tabelas e funções do banco de dados |
| `manifest.webmanifest`, `icon-*.png` | Ícone e dados para instalar na tela inicial |
