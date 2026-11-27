# Petros · Financeiro e Gestão de Obras (Exata Construtora)

- `index.html` – aplicativo online (dados no Supabase, tempo real, login e liberação de acesso).
- `versao-offline/PetrosFinanceiroObras.html` – cópia da versão que roda só no navegador, sem dados (histórico).
- `banco/supabase_schema.sql` – script do banco (tabelas, permissões por CNPJ, histórico oculto). Pode rodar de novo sem perder dados.
- `manifest.json`, `sw.js`, `icon-*.png` – deixam o app instalável no celular e no computador.

A chave que aparece no `index.html` é a chave pública (publishable) do Supabase: é feita para ficar no navegador.
Os dados ficam protegidos pelo login e pelas regras de acesso do banco. A chave secreta nunca vai para este repositório.
