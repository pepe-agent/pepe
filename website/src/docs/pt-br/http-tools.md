---
title: Chamadas HTTP
description: Deixe um agente chamar um endereço que você escolheu, como um webhook, sem que ele nunca veja o endereço nem a chave.
---

Às vezes um agente precisa disparar algo que fica atrás de uma chave que você não quer que ele
tenha: um webhook da sua ferramenta de automação, uma API interna, um formulário. Dar um shell
ou a própria chave para ele é a resposta errada, principalmente para um agente que atende o público.

Uma **chamada HTTP** tem o tamanho certo. Você escreve o endereço, o método e a chave uma vez.
O agente enxerga uma ferramenta com nome, descrição e os poucos campos que você liberou, e mais
nada. Ele não troca o endereço, não inclui campo que você não declarou e nunca lê a chave.

## Crie uma

Pelo terminal:

```bash
mix pepe http add send_pin \
  --url https://automacao.exemplo.com/webhook/send-pin \
  --description "Envia um código de uso único para o e-mail cadastrado em uma conta." \
  --header "Authorization: Bearer ${AUTOMACAO_TOKEN}" \
  --param "email:string:required:E-mail cadastrado"
```

Ou abra **Chamadas HTTP** no painel, ou peça a um agente que tenha a `manage_http` para montar
na conversa. Os três fazem a mesma coisa e seguem as mesmas regras.

- `--method` é `POST` por padrão. Com `GET`, os campos vão na query string; com os outros
  métodos, vão num corpo JSON.
- Um `--param` é `nome:tipo[:required][:descrição]`. Os tipos são `string`, `integer`, `number`
  e `boolean`. Repita a opção para cada campo.
- Escreva a chave como `${ENV_VAR}` para ela ficar fora do `config.json`. Uma chave colada em
  texto puro é salva e sinalizada, como acontece com um servidor MCP.
- `--timeout MS` muda a espera (15 segundos por padrão, no máximo 60).

## Entregue a um agente

O agente alcança a chamada como `http__<nome>`: `http__send_pin` é uma chamada, `http__*` são
todas. Coloque na lista de ferramentas do agente. Toda chamada passa pelo controle de permissão,
então um agente que precisa rodar sozinho, sem ninguém para aprovar, também a lista em
`auto_approve`.

Na conversa, um agente que administra o outro faz as duas coisas: "libere a chamada
`send_pin` para o `suporte` e deixe rodar sem perguntar" (`manage_agent` `add_tool` e depois
`allow_unattended`). No painel, marque a chamada em **Agentes**, em Ferramentas e em
Aprovação automática. Para liberar pelo terminal:

```bash
mix pepe agent tools suporte --add http__send_pin
```

## Autentique uma vez, use em várias chamadas

Uma **credencial** é a forma de autenticar que você cadastra uma vez, com um nome, e escolhe em
cada chamada. O Pepe monta o header, então não há base64 para fazer à mão.

| Tipo | Você informa | O que é enviado |
| --- | --- | --- |
| `basic` | usuário e senha | `Authorization: Basic …` |
| `bearer` | token | `Authorization: Bearer …` |
| `header` | nome e valor do header | esse header, como `X-API-Key` |

```bash
mix pepe http credential add automacao --type basic \
  --username "exec:op read 'op://Vault/automacao/username'" \
  --password "exec:op read 'op://Vault/automacao/password'"

mix pepe http add send_pin --url https://automation.example.com/webhook/send-pin \
  --description "Envia um código de uso único." --credential automacao
```

No painel é o botão **+ Nova credencial** na página **Chamadas HTTP**. Na conversa, peça a um
agente que tenha `manage_http`: "crie a credencial da automação com o usuário e a senha do meu
cofre e use na chamada send_pin". Ao mudar a credencial, todas as chamadas que a usam acompanham.

Para mudar uma chamada que já existe, use `update` (na conversa: "passe a send_pin para a credencial da
automação e tire o header Authorization antigo"; na linha de comando `mix pepe http update send_pin --credential automacao
--remove-header Authorization`). Ele muda só o que você citar e mantém o endereço, a descrição e os
parâmetros como estavam. A exceção é o `--param`: ao usá-lo, todo o conjunto de parâmetros é
substituído, então liste todos.

## Uma chave guardada no cofre

O header pode apontar para o seu cofre em vez de uma variável de ambiente, então a chave não
precisa ser copiada para o servidor:

```bash
--header "Authorization: exec:op read 'op://Cofre/item/campo'"
```

`exec:` roda um comando que imprime o segredo (1Password, HashiCorp Vault, a CLI de uma nuvem) e
`file:` lê de um arquivo. A referência é o valor inteiro do header, então o que ela devolve
precisa ser o header completo, como `Basic abc...`. O comando só enxerga as variáveis que você
listar em `secrets.vault_env`; no 1Password, `OP_SERVICE_ACCOUNT_TOKEN`. Peça a um agente para
incluir (`config_set secrets.vault_env`) ou escreva no `config.json`. Se o valor não puder ser
obtido, a chamada não é feita.

## O que a mantém segura

- O endereço e a chave ficam na configuração e nunca chegam ao modelo.
- Só os campos que você declarou são aceitos, com o tipo declarado. Campo extra, campo
  obrigatório faltando ou tipo errado são recusados antes de qualquer envio.
- Redirecionamentos não são seguidos, então um servidor não consegue mandar a chamada para outro lugar.
- O endereço é confiável porque foi você quem escreveu, então pode ser um endereço interno.
- O que volta é marcado como texto de fora. Se a resposta puder trazer o que desconhecidos
  escreveram (mensagem de cliente, chamado), ligue `untrusted`: o agente passa a pedir permissão
  antes de usar as outras ferramentas pré-aprovadas.
- Resposta com mais de 20.000 caracteres é cortada. Um status diferente de 2xx é devolvido como
  veio, porque "código errado" muitas vezes chega como 4xx e o agente precisa ler.

## Exemplo: confirmar quem pergunta antes de responder

Um agente de atendimento deve contar ao cliente como estão os anúncios, mas só ao dono da conta.
Essa checagem é da sua automação, não do bom senso do agente:

1. `http__send_pin(email)`: a automação procura a conta e envia um código para o e-mail
   cadastrado. A resposta é a mesma exista a conta ou não.
2. O cliente lê o código e informa ao agente.
3. `http__account_status(email, code)`: a automação confere o código e só então devolve os poucos
   campos que o agente pode compartilhar.

Faça o último passo conferir o código por conta própria. Se a consulta respondesse sem ele, um
agente convencido a chamá-la direto receberia os dados do mesmo jeito.
