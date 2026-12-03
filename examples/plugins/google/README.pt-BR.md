# Ferramentas Google Workspace

Agenda e Gmail como ferramentas para o seu agente do Pepe: ele consulta e cria compromissos, lê e responde e-mails e mantém a caixa de entrada em ordem.

## Ferramentas

| Ferramenta | O que faz |
|------|--------------|
| `gcal_upcoming` | Lista os próximos eventos do Google Calendar principal |
| `gcal_create_event` | Cria um evento (resumo, início, fim, descrição) |
| `gmail_search` | Busca no Gmail: id da mensagem e da conversa, data, se está não lida, remetente e assunto |
| `gmail_read` | Lê o corpo completo de uma mensagem ou da conversa inteira |
| `gmail_send` | Envia um e-mail novo em texto simples |
| `gmail_reply` | Responde na mesma conversa e se recusa a responder duas vezes o mesmo e-mail |
| `gmail_organize` | Marca como lido ou não lido, arquiva, aplica ou remove os seus marcadores |
| `gmail_spam` | Move para o spam (só como `malicious` ou `unrelated_advertising`) ou tira de lá |
| `gmail_trash` | Manda para a lixeira ou restaura; não existe exclusão definitiva |
| `gmail_claim` | Reserva um e-mail antes de trabalhar nele, para ser tratado uma vez só |

## Como liberar com segurança

Cada ação é uma ferramenta separada, para você liberar uma a uma. Ler e-mail ou agenda traz texto escrito por outra pessoa, então dali em diante aquela execução volta a pedir autorização para ferramentas já pré-aprovadas. Um agente que precisa agir sozinho sobre os e-mails recebidos precisa de `trust_untrusted_content`; deixando `gmail_spam` e `gmail_trash` fora do `auto_approve`, essas duas continuam esperando uma pessoa.

Uma resposta do tipo "não tenho interesse" ou "remova meu contato" não é spam. Em vez de `gmail_spam`, coloque a pessoa na sua lista de bloqueio (um marcador como `opt-out` resolve) e encerre com cordialidade.

`gmail_claim` impede que o mesmo e-mail seja tratado duas vezes: use `claim` antes de começar, `done` ao terminar (aplica o marcador `pepe-processed`) e `release` para desistir. Se uma execução morrer no meio, a reserva vence em 15 minutos. Já o `gmail_reply` recusa por conta própria responder um e-mail que já teve resposta.

## Instalação

```bash
pepe plugin install @jhonathas/google-workspace
pepe agent add assistant --tools gcal_upcoming,gcal_create_event,gmail_search,gmail_read,gmail_send,gmail_reply,gmail_organize,gmail_spam,gmail_trash,gmail_claim
```

## Acesso à conta Google

1. Num projeto do Google Cloud, ative as APIs do Calendar e do Gmail.
2. Crie um cliente OAuth do tipo "Desktop app".
3. Faça o consentimento uma vez com os escopos `https://www.googleapis.com/auth/calendar` e `https://www.googleapis.com/auth/gmail.modify`.
4. No painel, em Plugins, clique em Configurar e preencha o ID do cliente, o segredo e o refresh token. Também dá para usar as variáveis `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` e `GOOGLE_REFRESH_TOKEN`.

Quem já usava a versão 0.1.0 com o escopo `gmail.modify` não precisa autorizar de novo.
