---
title: Llamadas HTTP
description: Deja que un agente llame a una dirección que tú elegiste, como un webhook, sin que llegue a ver nunca ni la dirección ni la clave.
---

A veces un agente tiene que disparar algo que está detrás de una clave que no quieres que tenga:
un webhook de tu herramienta de automatización, una API interna, un formulario. Darle una shell o
la clave misma es la respuesta equivocada, sobre todo para un agente que atiende al público.

Una **llamada HTTP** tiene el tamaño justo. Escribes la dirección, el método y la clave una sola
vez. El agente ve una herramienta con nombre, descripción y los pocos campos que permitiste, y
nada más. No puede cambiar la dirección, no puede añadir un campo que no declaraste y nunca lee
la clave.

## Crea una

Desde la terminal:

```bash
mix pepe http add send_pin \
  --url https://automatizacion.ejemplo.com/webhook/send-pin \
  --description "Envía un código de un solo uso al correo registrado en una cuenta." \
  --header "Authorization: Bearer ${AUTOMATIZACION_TOKEN}" \
  --param "email:string:required:Correo registrado"
```

O abre **Llamadas HTTP** en el panel, o pídele a un agente que tenga `manage_http` que la monte
en la conversación. Las tres hacen lo mismo y siguen las mismas reglas.

- `--method` es `POST` por defecto. Con `GET`, los campos van en la query string; con los demás
  métodos, van en un cuerpo JSON.
- Un `--param` es `nombre:tipo[:required][:descripción]`. Los tipos son `string`, `integer`,
  `number` y `boolean`. Repite la opción por cada campo.
- Escribe la clave como `${ENV_VAR}` para que quede fuera de `config.json`. Una clave pegada en
  texto plano se guarda y se avisa, igual que con un servidor MCP.
- `--timeout MS` cambia la espera (15 segundos por defecto, 60 como máximo).

## Dásela a un agente

El agente llega a la llamada como `http__<nombre>`: `http__send_pin` es una llamada, `http__*`
son todas. Añádela a la lista de herramientas del agente. Cada llamada pasa por el control de
permisos, así que un agente que debe trabajar solo, sin nadie que apruebe, también la incluye en
`auto_approve`.

En la conversación, un agente que administra al otro hace las dos cosas: "dale a `soporte`
la llamada `send_pin` y que la ejecute sin preguntar" (`manage_agent` `add_tool` y después
`allow_unattended`). En el panel, marca la llamada en **Agentes**, en Herramientas y en
Aprobación automática. Para concederla desde la terminal:

```bash
mix pepe agent tools soporte --add http__send_pin
```

## Autentícate una vez y úsalo en varias llamadas

Una **credencial** es la forma de autenticarse que creas una sola vez, con un nombre, y eliges en
cada llamada. Pepe arma el encabezado, así que no hay que hacer base64 a mano.

| Tipo | Lo que indicas | Lo que se envía |
| --- | --- | --- |
| `basic` | usuario y contraseña | `Authorization: Basic …` |
| `bearer` | token | `Authorization: Bearer …` |
| `header` | nombre y valor del encabezado | ese encabezado, como `X-API-Key` |

```bash
mix pepe http credential add automatizacion --type basic \
  --username "exec:op read 'op://Vault/automatizacion/username'" \
  --password "exec:op read 'op://Vault/automatizacion/password'"

mix pepe http add send_pin --url https://automation.example.com/webhook/send-pin \
  --description "Envía un código de un solo uso." --credential automatizacion
```

En el panel es el botón **+ Nueva credencial** de la página **Llamadas HTTP**. En la conversación,
pídeselo a un agente que tenga `manage_http`: "crea la credencial de la automatización con el
usuario y la contraseña de mi bóveda y úsala en la llamada send_pin". Al cambiar la credencial,
todas las llamadas que la usan la siguen.

Para cambiar una llamada que ya existe, usa `update` (en la conversación: "pasa send_pin a la
credencial de la automatización y quita el header Authorization antiguo"; en la línea de comandos `mix pepe http update send_pin --credential
automatizacion --remove-header Authorization`). Solo cambia lo que indiques y deja la dirección, la
descripción y los parámetros como estaban. La excepción es `--param`: al usarlo se reemplaza todo
el conjunto de parámetros, así que indícalos todos.

## Una clave guardada en una bóveda

El encabezado puede apuntar a tu bóveda en lugar de a una variable de entorno, así la clave no
tiene que copiarse al servidor:

```bash
--header "Authorization: exec:op read 'op://Boveda/item/campo'"
```

`exec:` ejecuta un comando que imprime el secreto (1Password, HashiCorp Vault, la CLI de una nube)
y `file:` lo lee de un archivo. La referencia es el valor completo del encabezado, así que lo que
devuelve debe ser el encabezado entero, como `Basic abc...`. El comando solo ve las variables que
indiques en `secrets.vault_env`; con 1Password, `OP_SERVICE_ACCOUNT_TOKEN`. Pídele a un agente
que la añada (`config_set secrets.vault_env`) o escríbela en `config.json`. Si el valor no se
puede obtener, la llamada no se hace.

## Qué la mantiene segura

- La dirección y la clave viven en la configuración y nunca llegan al modelo.
- Solo se aceptan los campos que declaraste, con el tipo declarado. Un campo de más, uno
  obligatorio que falta o un tipo equivocado se rechazan antes de enviar nada.
- Las redirecciones no se siguen, así que un servidor no puede desviar la llamada a otro sitio.
- La dirección es de confianza porque la escribiste tú, así que puede ser interna.
- Lo que vuelve se marca como texto externo. Si la respuesta puede traer lo que escribieron
  desconocidos (un mensaje de cliente, un ticket), activa `untrusted`: el agente pasa a pedir
  permiso antes de usar sus otras herramientas preaprobadas.
- Una respuesta de más de 20 000 caracteres se corta. Un estado distinto de 2xx se devuelve tal
  cual, porque "código incorrecto" suele llegar como 4xx y el agente tiene que leerlo.

## Ejemplo: comprobar quién pregunta antes de responder

Un agente de atención debe contarle al cliente cómo van sus anuncios, pero solo al dueño de la
cuenta. Esa comprobación es de tu automatización, no del buen criterio del agente:

1. `http__send_pin(email)`: la automatización busca la cuenta y envía un código al correo
   registrado. La respuesta es la misma exista la cuenta o no.
2. El cliente lee el código y se lo dice al agente.
3. `http__account_status(email, code)`: la automatización comprueba el código y solo entonces
   devuelve los pocos campos que el agente puede compartir.

Haz que el último paso compruebe el código por sí mismo. Si la consulta respondiera sin él, un
agente al que convencieran de llamarla directamente recibiría los datos igualmente.
