# Canal Chatwoot (plugin de exemplo)

Coloca um agente do Pepe atrás de uma caixa de entrada do [Chatwoot](https://www.chatwoot.com), em todos os canais que essa caixa atende.

O agente só responde conversas que o Chatwoot marca como `pending`. Quando uma pessoa assume (`open`), ele se cala, e volta a responder quando a conversa retorna para `pending`.

## Instalação

```bash
pepe plugin install @jhonathas/chatwoot
```

## Configuração

1. No Chatwoot, crie um AgentBot e aponte a URL de webhook dele para `https://SEU_HOST/webhooks/<projeto>/chatwoot/<slug>`. Conecte o bot à caixa de entrada.
2. No Pepe, crie a conexão do Chatwoot em Integrações e preencha a URL do Chatwoot, o ID da conta, o token de acesso da API e o segredo do webhook (o segredo do AgentBot).

O segredo do webhook é obrigatório. O Pepe confere a assinatura que o Chatwoot coloca em cada entrega e recusa o que vier sem assinatura, com assinatura errada ou com mais de cinco minutos, então mantenha os relógios dos dois servidores sincronizados. Uma versão do Chatwoot que não assina os webhooks de AgentBot não serve. Só uma instância de desenvolvimento aceita requisições sem assinatura.
