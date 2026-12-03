# Canal Chatwoot (plugin de exemplo)

Coloca um agente do Pepe atrás de uma caixa de entrada do [Chatwoot](https://www.chatwoot.com), em todos os canais que essa caixa atende.

O agente só responde conversas que o Chatwoot marca como `pending`. Quando uma pessoa assume (`open`), ele se cala, e volta a responder quando a conversa retorna para `pending`.

## O que o agente pode fazer na conversa

O agente age terminando a resposta com uma diretiva. O canal a executa na conversa que está sendo respondida e nunca a mostra ao cliente. A diretiva não tem campo para ID de conversa e não precisa de permissão de ferramenta, então funciona em uma conexão de atendimento (Suporte).

| Diretiva | Campos | O que acontece |
|---|---|---|
| `[[CHATWOOT_HANDOFF]]` | `message`, `reason` | Avisa o cliente uma vez, deixa uma nota privada, atribui o time ou a pessoa se configurado, abre a conversa e confirma que ficou aberta |
| `[[CHATWOOT_RESOLVE]]` | `message`, `reason` | Envia a despedida, anota o motivo e resolve, a menos que uma pessoa já tenha assumido |
| `[[CHATWOOT_NOTE]]` | `text` | Nota privada para a equipe |
| `[[CHATWOOT_LABELS]]` | `labels` (separadas por vírgula, em uma linha) | Adiciona etiquetas, mantendo as que já existem |
| `[[CHATWOOT_PRIORITY]]` | `priority`: `urgent`, `high`, `medium`, `low` ou `none` | Define a prioridade |

`HANDOFF` e `RESOLVE` também aceitam `labels` e `priority`. Várias diretivas podem ir na mesma resposta.

Cole algo assim nas instruções do agente:

````markdown
Você atende pelo Chatwoot. Escreva primeiro a resposta e coloque qualquer diretiva bem no final.
Quando o cliente precisar de uma pessoa, termine com:

```text
[[CHATWOOT_HANDOFF]]
message: Vou encaminhar seu caso para um especialista da equipe.
reason: uma linha dizendo o motivo
```

Quando o assunto estiver resolvido e o cliente se despedir, termine com [[CHATWOOT_RESOLVE]].
Nunca prometa encaminhar um caso sem a diretiva de transferência.
````

Repetir a transferência em uma conversa que já está aberta não faz nada. Se o Chatwoot recusar a abertura, o erro vai para o log do Pepe, a próxima transferência tenta de novo e, durante a hora seguinte, não avisa o cliente uma segunda vez.

## O que ele lê

- E-mail sem corpo é lido pelo assunto.
- E-mail automático não é respondido: respostas automáticas e remetentes como `no-reply` ou `mailer-daemon`. Essas conversas ficam em Pendentes.
- Anexos (imagens, áudio, documentos, vídeo) são baixados do Chatwoot conectado e entregues ao agente, que também pode enviar arquivos. Para isso o endereço do Chatwoot precisa ser público e HTTPS.
- Enquanto o agente trabalha, o Chatwoot mostra que ele está digitando.

## Configurações opcionais

| Configuração | Para que serve |
|---|---|
| Handoff message | Dita ao cliente quando a diretiva não traz `message`, depois da resposta se houver |
| Handoff note | Começo da nota privada, antes do motivo |
| Handoff team ID, Handoff agent ID | Para onde vai a transferência |

No Chatwoot 4.19.1, o token de acesso do próprio AgentBot basta para tudo acima. Não é preciso um token de administrador. Versões mais antigas podem não deixar o robô ler a conversa nem gerenciar etiquetas, e o log do Pepe mostra essas recusas.

## Instalação

```bash
pepe plugin install @jhonathas/chatwoot
```

## Configuração

1. No Chatwoot, crie um AgentBot e aponte a URL de webhook dele para `https://SEU_HOST/webhooks/<projeto>/chatwoot/<slug>`. Conecte o bot à caixa de entrada.
2. No Pepe, crie a conexão do Chatwoot em Integrações e preencha a URL do Chatwoot, o ID da conta, o token de acesso da API e o segredo do webhook (o segredo do AgentBot).

O segredo do webhook é obrigatório. O Pepe confere a assinatura que o Chatwoot coloca em cada entrega e recusa o que vier sem assinatura, com assinatura errada ou com mais de cinco minutos, então mantenha os relógios dos dois servidores sincronizados. Uma versão do Chatwoot que não assina os webhooks de AgentBot não serve. Só uma instância de desenvolvimento aceita requisições sem assinatura.
