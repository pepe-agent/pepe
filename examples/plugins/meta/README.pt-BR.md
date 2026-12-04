# Canais WhatsApp, Instagram e Messenger (plugin de exemplo)

Coloca um agente do Pepe na sua conta profissional do Instagram e na sua Página do Facebook: mensagens diretas e comentários, e no seu número de WhatsApp. Um pacote, três canais: `whatsapp`, `instagram` e `messenger`.

## Instalação

```bash
pepe plugin install @jhonathas/meta
```

## WhatsApp

O WhatsApp antes vinha dentro do Pepe. As conexões que já existiam voltam a funcionar assim que este plugin é instalado, com as mesmas configurações e a mesma URL de retorno. Para criar uma nova:

```bash
pepe gateway whatsapp add support --agent helpdesk --phone-number-id 123456789012345 \
  --access-token '${WA_TOKEN}' --app-secret '${WA_APP_SECRET}' --verify-token minha-palavra
```

O guia completo está em https://pepe-agent.com/pt-br/docs/whatsapp/. As seções abaixo valem só para Instagram e Messenger: transferência, horas em silêncio e diretivas não se aplicam ao WhatsApp.

## Configuração na Meta

1. Crie um app em developers.facebook.com e adicione o Instagram (com Instagram Login) e, para a Página, o Messenger.
2. No Pepe, em Integrações, crie uma conexão por canal, ligada a um agente, no modo Suporte. Preencha o token de acesso, o segredo do app e um token de verificação à sua escolha.
3. Nas configurações de Webhooks do app, defina a URL de retorno como `https://SEU_HOST/webhooks/<projeto>/instagram/<slug>` (ou `.../messenger/<slug>`), com o mesmo token de verificação.
4. Assine os campos. Instagram: `messages`, `message_echoes`, `comments`. Página: `messages`, `message_echoes`, `feed`. Inscreva também a conta ou a Página no app.
5. Publique o app (modo Live).

Permissões. Instagram: `instagram_business_basic`, `instagram_business_manage_messages`, `instagram_business_manage_comments`. Página: `pages_messaging`, `pages_manage_metadata`, `pages_read_engagement`, `pages_show_list`, `pages_read_user_content`, `pages_manage_engagement`.

Para contas que são suas ou que você administra, a visão geral da Meta diz que o acesso Standard basta, mas a página de webhooks pede acesso Advanced para as notificações de comentário do Instagram. Teste os comentários no seu app antes de contar com eles. Contas de outras pessoas exigem a revisão do app e a verificação da empresa.

Se as entregas do Instagram forem recusadas por assinatura, tente o segredo do app do Instagram que aparece no painel, no lugar do segredo do app.

Um app da Meta tem uma única URL de retorno para Instagram e uma para Páginas, então cada conexão precisa do próprio app.

## Configurações

| Configuração | Para que serve |
|---|---|
| Comments | `off` (padrão), `public` responde embaixo do comentário, `private` responde em mensagem direta |
| Quiet hours after a person | Por quanto tempo o agente fica em silêncio com um cliente que uma pessoa respondeu ou assumiu (padrão 12) |

## O que o agente pode fazer

Ele termina a resposta com uma diretiva que o cliente nunca vê.

| Diretiva | O que acontece |
|---|---|
| `[[META_HANDOFF]]` com `message`, `reason` | Envia a mensagem, registra o motivo no log do Pepe e fica em silêncio com aquele cliente |
| `[[META_PRIVATE]]` com `message` | Em um comentário, envia também a mensagem no privado. A Meta permite uma por comentário |
| `[[META_SKIP]]` | Não responde nada, para spam ou um emoji solto |

Cole algo assim nas instruções do agente:

````markdown
Você atende no Instagram e no Facebook. Responda curto. Escreva primeiro a resposta e as diretivas no final.
Mensagem que começa com "Public comment by" é visível para todos: nunca coloque ali preço
específico do cliente, pedido ou dado pessoal. Para isso use [[META_PRIVATE]].
Para spam ou um emoji solto, responda apenas [[META_SKIP]].
Quando o cliente precisar de uma pessoa, termine com:

```text
[[META_HANDOFF]]
message: Vou chamar alguém da equipe.
reason: uma linha dizendo o motivo
```
````

## Como uma pessoa assume

Responda pela caixa do Instagram ou da Página e o agente fica em silêncio com aquele cliente pelas horas configuradas. Isso exige o campo `message_echoes` assinado. Outra ferramenta enviando pela mesma conta conta como uma pessoa. A transferência não avisa ninguém sozinha: a conversa está na caixa de entrada e o motivo está no log do Pepe.

## Limites

- A Meta só deixa responder quem escreveu primeiro, em até 24 horas da última mensagem. Um comentário permite uma mensagem privada, em até 7 dias.
- Só comentários novos de primeiro nível são respondidos, não respostas dentro de uma conversa de comentários.
- Mensagens são cortadas em 1000 bytes.
- Fotos, áudios, vídeos e documentos enviados pelo cliente chegam ao agente. O agente ainda não envia arquivos.
