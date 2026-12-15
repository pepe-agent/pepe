---
title: Chamadas HTTP
description: Deixa um agente chamar um endereço que escolheste, como um webhook, sem que ele alguma vez veja o endereço nem a chave.
---

Por vezes um agente tem de disparar algo que está atrás de uma chave que não queres que ele
tenha: um webhook da tua ferramenta de automação, uma API interna, um formulário. Dar-lhe uma
shell ou a própria chave é a resposta errada, sobretudo num agente que atende o público.

Uma **chamada HTTP** tem o tamanho certo. Escreves o endereço, o método e a chave uma só vez.
O agente vê uma ferramenta com nome, descrição e os poucos campos que permitiste, e mais nada.
Não troca o endereço, não acrescenta campos que não declaraste e nunca lê a chave.

## Cria uma

Pelo terminal:

```bash
mix pepe http add send_pin \
  --url https://automacao.exemplo.com/webhook/send-pin \
  --description "Envia um código de utilização única para o e-mail registado numa conta." \
  --header "Authorization: Bearer ${AUTOMACAO_TOKEN}" \
  --param "email:string:required:E-mail registado"
```

Ou abre **Chamadas HTTP** no painel, ou pede a um agente que tenha a `manage_http` para a montar
na conversa. As três fazem o mesmo e seguem as mesmas regras.

- `--method` é `POST` por omissão. Com `GET`, os campos vão no query string; com os outros
  métodos, vão num corpo JSON.
- Um `--param` é `nome:tipo[:required][:descrição]`. Os tipos são `string`, `integer`, `number`
  e `boolean`. Repete a opção para cada campo.
- Escreve a chave como `${ENV_VAR}` para ficar fora do `config.json`. Uma chave colada em texto
  simples fica guardada e sinalizada, como acontece com um servidor MCP.
- `--timeout MS` muda a espera (15 segundos por omissão, no máximo 60).

## Atribui a um agente

O agente chega à chamada como `http__<nome>`: `http__send_pin` é uma chamada, `http__*` são
todas. Acrescenta-a à lista de ferramentas do agente. Cada chamada passa pelo controlo de
permissões, por isso um agente que tem de trabalhar sozinho, sem ninguém para aprovar, também a
inclui em `auto_approve`.

Na conversa, um agente que administra o outro faz as duas coisas: "dá a chamada
`send_pin` ao `suporte` e deixa correr sem perguntar" (`manage_agent` `add_tool` e depois
`allow_unattended`). No painel, assinala a chamada em **Agentes**, em Ferramentas e em
Aprovação automática. Para a atribuir pelo terminal:

```bash
mix pepe agent tools suporte --add http__send_pin
```

## Autentica uma vez, usa em várias chamadas

Uma **credencial** é a forma de autenticar que registas uma vez, com um nome, e escolhes em cada
chamada. O Pepe monta o header, por isso não há base64 para fazer à mão.

| Tipo | O que indicas | O que é enviado |
| --- | --- | --- |
| `basic` | utilizador e palavra-passe | `Authorization: Basic …` |
| `bearer` | token | `Authorization: Bearer …` |
| `header` | nome e valor do header | esse header, como `X-API-Key` |

```bash
mix pepe http credential add automacao --type basic \
  --username "exec:op read 'op://Vault/automacao/username'" \
  --password "exec:op read 'op://Vault/automacao/password'"

mix pepe http add send_pin --url https://automation.example.com/webhook/send-pin \
  --description "Envia um código de utilização única." --credential automacao
```

No painel é o botão **+ Nova credencial** na página **Chamadas HTTP**. Na conversa, pede a um
agente que tenha `manage_http`: "cria a credencial da automação com o utilizador e a palavra-passe
do meu cofre e usa-a na chamada send_pin". Ao alterares a credencial, todas as chamadas que a usam
acompanham.

Para alterar uma chamada que já existe, usa `update` (na conversa: "passa a send_pin para a credencial da
automação e tira o header Authorization antigo"; na linha de comandos `mix pepe http update send_pin --credential automacao
--remove-header Authorization`). Só muda o que indicares e mantém o endereço, a descrição e os
parâmetros como estavam. A exceção é o `--param`: ao usá-lo, todo o conjunto de parâmetros é
substituído, por isso indica-os todos.

## Uma chave guardada no cofre

O header pode apontar para o teu cofre em vez de uma variável de ambiente, por isso a chave não
tem de ser copiada para o servidor:

```bash
--header "Authorization: exec:op read 'op://Cofre/item/campo'"
```

`exec:` corre um comando que imprime o segredo (1Password, HashiCorp Vault, a CLI de uma cloud) e
`file:` lê-o de um ficheiro. A referência é o valor inteiro do header, pelo que o que devolve tem
de ser o header completo, como `Basic abc...`. O comando só vê as variáveis que indicares em
`secrets.vault_env`; no 1Password, `OP_SERVICE_ACCOUNT_TOKEN`. Pede a um agente que a
acrescente (`config_set secrets.vault_env`) ou escreve-a no `config.json`. Se o valor não puder
ser obtido, a chamada não é feita.

## O que a mantém segura

- O endereço e a chave ficam na configuração e nunca chegam ao modelo.
- Só são aceites os campos que declaraste, com o tipo declarado. Um campo a mais, um obrigatório
  em falta ou um tipo errado são recusados antes de se enviar fosse o que fosse.
- Os redirecionamentos não são seguidos, por isso um servidor não consegue desviar a chamada.
- O endereço é de confiança porque foste tu a escrevê-lo, logo pode ser interno.
- O que volta vem marcado como texto externo. Se a resposta puder trazer o que desconhecidos
  escreveram (mensagem de cliente, pedido de suporte), ativa `untrusted`: o agente passa a pedir
  autorização antes de usar as outras ferramentas pré-aprovadas.
- Uma resposta com mais de 20 000 caracteres é cortada. Um estado diferente de 2xx é devolvido
  tal como veio, porque "código errado" chega muitas vezes como 4xx e o agente tem de o ler.

## Exemplo: confirmar quem pergunta antes de responder

Um agente de atendimento deve dizer ao cliente como estão os anúncios, mas só ao dono da conta.
Essa verificação pertence à tua automação, não ao bom senso do agente:

1. `http__send_pin(email)`: a automação procura a conta e envia um código para o e-mail
   registado. A resposta é igual, exista a conta ou não.
2. O cliente lê o código e diz-o ao agente.
3. `http__account_status(email, code)`: a automação confere o código e só então devolve os
   poucos campos que o agente pode partilhar.

Faz com que o último passo confira o código por si. Se a consulta respondesse sem ele, um agente
convencido a chamá-la diretamente receberia os dados na mesma.
