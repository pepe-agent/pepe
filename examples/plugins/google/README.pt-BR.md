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
| `gmail_claim` | Reserva um e-mail por um tempo, para duas execuções não trabalharem nele juntas |
| `google_connect` | Conecta uma conta Google pela conversa: um link para aprovar, e o token é guardado |

## Como liberar com segurança

Cada ação é uma ferramenta separada, para você liberar uma a uma. Ler e-mail ou agenda traz texto escrito por outra pessoa, então dali em diante aquela execução volta a pedir autorização para ferramentas já pré-aprovadas. Um agente que precisa agir sozinho sobre os e-mails recebidos precisa de `trust_untrusted_content`; deixando `gmail_spam` e `gmail_trash` fora do `auto_approve`, essas duas continuam esperando uma pessoa.

Uma resposta do tipo "não tenho interesse" ou "remova meu contato" não é spam. Em vez de `gmail_spam`, coloque a pessoa na sua lista de bloqueio (um marcador como `opt-out` resolve) e encerre com cordialidade.

`gmail_claim` evita que duas execuções trabalhem no mesmo e-mail: o `claim`, antes de começar, devolve uma reserva, e o `done` (aplica o marcador `pepe-processed`) e o `release` só funcionam com ela. A reserva dura 15 minutos, então a execução precisa terminar nesse prazo: depois disso outra pode reservar o e-mail, mesmo que a primeira ainda esteja trabalhando. É também o que libera o e-mail quando uma execução morre no meio.

É uma reserva temporária, e não uma garantia de que algo será feito uma única vez. Se a execução parar depois de enviar e antes do `done`, o e-mail volta a poder ser reservado. Por isso, o que agir sobre ele precisa poder ser repetido sem dano, ou conferir antes o que já foi enviado. O `gmail_reply` faz essa conferência sozinho e recusa responder um e-mail que já teve resposta.

## Várias caixas de e-mail

O que está em Configurar é a conta padrão. Crie outras, com nome, e escolha quais agentes usam cada uma (precisa de um Pepe com contas nomeadas de plugin):

```bash
pepe plugin account google set vendas --refresh-token '${GOOGLE_REFRESH_VENDAS}'
pepe plugin account google allow vendas vendedor
pepe plugin account google deny default vendedor
```

`${GOOGLE_REFRESH_VENDAS}` é uma referência: defina essa variável, com o token gerado no consentimento, no ambiente em que o Pepe roda. 

Um agente que não recebeu nada usa só a conta padrão. Cada conta nomeada precisa do próprio refresh token (faça o consentimento logado naquela caixa) e aproveita o mesmo cliente OAuth. Com várias contas, as ferramentas recebem `account`; use a mesma de onde veio o id da mensagem. A reserva do `gmail_claim` é separada por conta.

## Instalação

```bash
pepe plugin install @jhonathas/google-workspace
pepe agent add assistant --tools gcal_upcoming,gcal_create_event,gmail_search,gmail_read,gmail_send,gmail_reply,gmail_organize,gmail_spam,gmail_trash,gmail_claim
```

## Acesso à conta Google

1. Num projeto do Google Cloud, ative as APIs do Calendar e do Gmail.
2. Crie um cliente OAuth do tipo "Desktop app".
3. No painel, em Plugins, clique em Configurar e preencha o ID do cliente e o segredo. Também dá para usar as variáveis `GOOGLE_CLIENT_ID` e `GOOGLE_CLIENT_SECRET`.
4. Dê a ferramenta `google_connect` a um agente e peça "conecte meu Gmail". Ele manda um link do Google, você entra na conta e escolhe **Permitir**. O navegador termina numa página que não carrega (`http://localhost...`), e isso é esperado: copie o endereço inteiro da barra e mande de volta na conversa. O Pepe troca esse endereço pelo token e o guarda, sem mostrá-lo. Enquanto o app OAuth for externo e estiver em "Testing", inclua a sua conta Google em **Usuários de teste** (tela de consentimento OAuth, Público), senão o Google recusa a aprovação com `access_denied`.

Se preferir fazer à mão, o consentimento usa os escopos `https://www.googleapis.com/auth/calendar` e `https://www.googleapis.com/auth/gmail.modify`, e o refresh token vai no mesmo diálogo de Configurar ou na variável `GOOGLE_REFRESH_TOKEN`. Para uma caixa nomeada, use o `google_connect` com a `account` dela.

Quem já tem um refresh token válido do mesmo cliente OAuth, com esses escopos, pode continuar usando. Quem usava só o token de acesso precisa fazer o consentimento para obter um refresh token.

Enquanto o app OAuth for externo e estiver com o status de publicação "Testing", o Google vence o refresh token em 7 dias. Para uso sem acompanhamento, publique o app (ou deixe-o interno no seu Workspace). Se o token venceu, refaça o consentimento e troque o valor.
